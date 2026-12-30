// SPDX-License-Identifier: AGPL-3.0-only
// Quatriq's bridge to OrcaSlicer's libslic3r. It loads Orca's own U1 presets, joins the printer, process and four
// filament presets the way Orca's window does (PresetBundle::construct_full_config), builds one object from the
// app's parts, and runs Print::process and export_gcode.
#include "quatriq_engine.h"

#include <libslic3r/libslic3r.h>
#include <libslic3r/Exception.hpp>
#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Orient.hpp>
#include <libslic3r/PresetBundle.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/Thread.hpp>
#include <libslic3r/TriangleMesh.hpp>
#include <libslic3r/Utils.hpp>

#include <boost/filesystem.hpp>
#include <nlohmann/json.hpp>
#include <tbb/global_control.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

using namespace Slic3r;

namespace {

constexpr const char *PRINTER = "Snapmaker U1 (0.4 nozzle)";
constexpr int TOOLHEADS = 4;

struct Problem : std::runtime_error { using std::runtime_error::runtime_error; };

// libslic3r keeps its directories and some speed tables in globals, so jobs take turns.
std::mutex g_turn;

// Orca's presets for the U1, read once: about a second on a Mac, and they never change while the app runs.
struct Presets {
    PresetBundle library, snapmaker;
    std::string from;
};
Presets &presets(const std::string &profiles) {
    static std::unique_ptr<Presets> loaded;
    if (!loaded || loaded->from != profiles) {
        auto p = std::make_unique<Presets>();
        p->from = profiles;
        const auto rule = ForwardCompatibilitySubstitutionRule::EnableSilent;
        p->library.load_vendor_configs_from_json(profiles, PresetBundle::ORCA_FILAMENT_LIBRARY, PresetBundle::LoadSystem, rule, nullptr, false);
        p->snapmaker.load_vendor_configs_from_json(profiles, "Snapmaker", PresetBundle::LoadSystem, rule, &p->library, false);
        loaded = std::move(p);
    }
    return *loaded;
}

Preset find(PresetCollection &all, const std::string &name, const char *kind) {
    const Preset *p = all.find_preset(name, false, true);
    if (p == nullptr) throw Problem(std::string("Orca has no ") + kind + " profile called \"" + name + "\".");
    return *p;
}

// Puts one value into a preset. Text goes in as it is, line breaks and all. A list, which is how Orca keeps anything
// that can differ by nozzle, gets the one value for every place it has.
void put(DynamicPrintConfig &config, const std::string &key, const std::string &value) {
    const ConfigOptionDef *def = config.def()->get(key);
    if (def == nullptr) throw Problem("Orca has no setting called \"" + key + "\".");
    const auto *list = dynamic_cast<const ConfigOptionVectorBase *>(config.option(key));
    const size_t count = list != nullptr ? std::max<size_t>(1, list->size()) : 1;
    if (def->type == coString) { config.set_key_value(key, new ConfigOptionString(value)); return; }
    if (def->type == coStrings) { config.set_key_value(key, new ConfigOptionStrings(std::vector<std::string>(count, value))); return; }
    std::string text = value;
    if (list != nullptr && value.find(',') == std::string::npos) for (size_t i = 1; i < count; ++i) text += "," + value;
    ConfigSubstitutionContext strict(ForwardCompatibilitySubstitutionRule::Disable);
    const std::string label = def->full_label.empty() ? def->label : def->full_label;
    try { config.set_deserialize(key, text, strict); } catch (const std::exception &) { throw Problem("\"" + value + "\" doesn't work for " + label + "."); }
}

struct CornerHash {
    size_t operator()(const std::array<uint32_t, 3> &k) const {
        size_t h = k[0];
        h = h * 0x9e3779b97f4a7c15ull ^ k[1];
        return h * 0x9e3779b97f4a7c15ull ^ k[2];
    }
};

// The slicer follows edges that triangles share, so equal corners become one. `kept` says which of the app's
// triangles each of the mesh's came from, since a triangle that collapses is left out and paint goes by number.
TriangleMesh weld(const quatriq_part &part, std::vector<int64_t> &kept) {
    indexed_triangle_set its;
    std::unordered_map<std::array<uint32_t, 3>, int, CornerHash> seen;
    seen.reserve(size_t(part.triangles));
    its.indices.reserve(size_t(part.triangles));
    for (int64_t t = 0; t < part.triangles; ++t) {
        int id[3];
        for (int c = 0; c < 3; ++c) {
            const float *p = part.corners + (t * 3 + c) * 3;
            std::array<uint32_t, 3> key;
            float v[3];
            for (int a = 0; a < 3; ++a) {
                if (!std::isfinite(p[a])) throw Problem("The model has a corner in an impossible place.");
                v[a] = p[a] == 0 ? 0.f : p[a];
                std::memcpy(&key[a], &v[a], 4);
            }
            auto [at, added] = seen.try_emplace(key, int(its.vertices.size()));
            if (added) its.vertices.emplace_back(v[0], v[1], v[2]);
            id[c] = at->second;
        }
        if (id[0] == id[1] || id[1] == id[2] || id[0] == id[2]) continue;
        its.indices.emplace_back(id[0], id[1], id[2]);
        kept.push_back(t);
    }
    if (its.indices.empty()) throw Problem(std::string("\"") + (part.name ? part.name : "Part") + "\" has nothing to print.");
    return TriangleMesh(std::move(its));
}

// Corners the prime tower could stand in, best first: the back left, where Orca puts it, then the others nothing on the
// plate reaches into. The ribs and brim reach past the tower's own width, so it stands 15 mm in from the front and left
// and 20 mm from the far edges. Print::validate has the last word on each.
std::vector<Vec2d> tower_places(const std::vector<BoundingBoxf3> &things, double width) {
    const double near = 15, far = 250 - width, reach = 14;
    std::vector<Vec2d> open;
    for (const Vec2d &c : {Vec2d(near, far), Vec2d(far, far), Vec2d(far, near), Vec2d(near, near)})
        if (std::none_of(things.begin(), things.end(), [&](const BoundingBoxf3 &b) {
                return c.x() - reach <= b.max.x() && c.x() + width + reach >= b.min.x() && c.y() - reach <= b.max.y() && c.y() + width + reach >= b.min.y();
            })) open.push_back(c);
    return open;
}

void say(quatriq_result &r, const std::string &text) { std::snprintf(r.message, sizeof r.message, "%s", text.c_str()); }

} // namespace

void quatriq_free(char *text) { std::free(text); }

char *quatriq_settings(const char *resources, const char *work, int32_t kind, const char *preset, const char *keys) {
    if (resources == nullptr || work == nullptr || preset == nullptr || keys == nullptr) return nullptr;
    std::lock_guard<std::mutex> turn(g_turn);
    try {
        set_logging_level(1);
        set_resources_dir(resources); set_data_dir(work); set_temporary_dir(work);
        Presets &all = presets((boost::filesystem::path(resources) / "profiles").string());
        const Preset from = kind == 0 ? find(all.snapmaker.prints, preset, "print") : find(all.snapmaker.filaments, preset, "filament");
        nlohmann::json out = nlohmann::json::array();
        std::istringstream lines(keys);
        for (std::string key; std::getline(lines, key);) {
            const ConfigOptionDef *def = from.config.def()->get(key);
            const ConfigOption *now = from.config.option(key);
            if (def == nullptr || now == nullptr) continue;
            const auto *list = dynamic_cast<const ConfigOptionVectorBase *>(now);
            std::string value, type;
            switch (def->type) {
            case coString: value = static_cast<const ConfigOptionString *>(now)->value; type = "text"; break;
            case coStrings: { const auto &v = static_cast<const ConfigOptionStrings *>(now)->values; value = v.empty() ? "" : v.front(); type = "text"; break; }
            case coBool: case coBools: type = "switch"; break;
            case coEnum: case coEnums: type = "choice"; break;
            case coInt: case coInts: type = "whole"; break;
            case coFloat: case coFloats: type = "number"; break;
            case coPercent: case coPercents: type = "percent"; break;
            case coFloatOrPercent: case coFloatsOrPercents: type = "either"; break;
            default: continue;
            }
            if (type != "text") {
                if (list == nullptr) value = now->serialize();
                else {
                    // One value stands for the list when they're all the same, which is nearly always.
                    const std::vector<std::string> v = list->vserialize();
                    if (v.empty()) continue;
                    value = std::all_of(v.begin(), v.end(), [&](const std::string &s) { return s == v.front(); }) ? v.front() : now->serialize();
                }
            }
            nlohmann::json j = {{"key", key}, {"type", type}, {"value", value}, {"label", def->label.empty() ? def->full_label : def->label}, {"tip", def->tooltip}, {"unit", def->sidetext},
                                {"lines", def->multiline || def->is_code || def->full_width}, {"optional", def->nullable}};
            if (def->min > -1e8f) j["min"] = def->min;
            if (def->max < 1e8f) j["max"] = def->max;
            if (type == "choice") {
                j["choices"] = def->enum_values;
                j["names"] = def->enum_labels.size() == def->enum_values.size() ? def->enum_labels : def->enum_values;
            }
            out.push_back(std::move(j));
        }
        const std::string text = out.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
        return strdup(text.c_str());
    } catch (...) { return nullptr; }
}

bool quatriq_orient(const float *corners, int64_t triangles, float rotation[9]) {
    if (corners == nullptr || triangles <= 0 || rotation == nullptr) return false;
    try {
        quatriq_part part{};
        part.name = "Model"; part.corners = corners; part.triangles = triangles;
        std::vector<int64_t> kept;
        orientation::OrientMeshs all(1);
        all.front().mesh = weld(part, kept);
        orientation::OrientParams how;
        how.progressind = [](unsigned, std::string) {};
        how.stopcondition = [] { return false; };
        // What Orca's window uses unless told otherwise: setMinimalSupportAreaPrams in its OrientJob.cpp.
        how.TAR_A = 0.015f; how.TAR_B = 0.177f; how.RELATIVE_F = 20; how.CONTOUR_F = 0.5f; how.BOTTOM_F = 2.5f; how.BOTTOM_HULL_F = 0.1f;
        how.TAR_C = 0.1f; how.TAR_D = 1; how.TAR_E = 0.0115f; how.FIRST_LAY_H = 0.2f; how.VECTOR_TOL = -0.00083f; how.NEGL_FACE_SIZE = 0.01f;
        how.ASCENT = -0.5f; how.PLAFOND_ADV = 0.0599f; how.CONTOUR_AMOUNT = 0.0182427f; how.OV_H = 2.574f; how.height_offset = 2.3728f;
        how.height_log = 0.041375f; how.height_log_k = 1.9325457f; how.LAF_MAX = 0.999f; how.LAF_MIN = 0.97f; how.TAR_LAF = 0.001f; how.TAR_PROJ_AREA = 0.1f;
        how.BOTTOM_MIN = 0.1f; how.BOTTOM_MAX = 2000; how.height_to_bottom_hull_ratio_MIN = 1; how.BOTTOM_HULL_MAX = 2000; how.APPERANCE_FACE_SUPP = 3;
        how.overhang_angle = 60; how.use_low_angle_face = true; how.min_volume = false;
        orientation::orient(all, {}, how);
        const Matrix3d &m = all.front().rotation_matrix;
        for (int r = 0; r < 3; ++r) for (int c = 0; c < 3; ++c) { if (!std::isfinite(m(r, c))) return false; rotation[r * 3 + c] = float(m(r, c)); }
        return true;
    } catch (...) { return false; }
}

const char *quatriq_engine_version(void) { return QUATRIQ_ORCA_VERSION; }

quatriq_status quatriq_slice(const char *resources, const char *work, const quatriq_job *job, quatriq_progress progress, void *context, quatriq_result *result) {
    if (resources == nullptr || work == nullptr || job == nullptr || result == nullptr) return QUATRIQ_FAILED;
    *result = {};
    std::lock_guard<std::mutex> turn(g_turn);
    std::atomic<bool> stopped{false};
    auto tell = [&](int percent, const char *what) {
        if (progress != nullptr && !progress(context, std::clamp(percent, 0, 100), what)) stopped = true;
        return !stopped;
    };
    bool wrote = false;
    try {
        if (!tell(0, "Getting ready")) return QUATRIQ_STOPPED;
        set_logging_level(1);
        set_resources_dir(resources);
        set_data_dir(work);
        set_temporary_dir(work);
        Presets &all = presets((boost::filesystem::path(resources) / "profiles").string());

        // --- The settings: printer, process, and what's in each toolhead.
        Preset printer = find(all.snapmaker.printers, PRINTER, "printer");
        Preset process = find(all.snapmaker.prints, job->process, "print");
        std::vector<Preset> filaments;
        for (int i = 0; i < TOOLHEADS; ++i) filaments.push_back(find(all.snapmaker.filaments, job->filament[i], "filament"));

        DynamicPrintConfig project;
        for (int i = 0; i < job->setting_count; ++i) {
            // The plate belongs to the project, not to the print preset.
            put(std::strcmp(job->keys[i], "curr_bed_type") == 0 ? project : process.config, job->keys[i], job->values[i]);
        }
        for (int i = 0; i < job->filament_setting_count; ++i) {
            const int head = job->filament_heads[i];
            if (head >= 0 && head < TOOLHEADS) put(filaments[size_t(head)].config, job->filament_keys[i], job->filament_values[i]);
        }
        if (!project.has("curr_bed_type")) project.set_key_value("curr_bed_type", new ConfigOptionEnum<BedType>(btPTE));

        auto *colors = new ConfigOptionStrings();
        for (int i = 0; i < TOOLHEADS; ++i) colors->values.emplace_back(job->color[i] ? job->color[i] : "#B9BABD");
        project.set_key_value("filament_colour", colors);
        // Filament 1 is toolhead 1, and so on. The app has already decided which color goes where.
        project.set_key_value("filament_map_mode", new ConfigOptionEnum<FilamentMapMode>(fmmManual));
        project.set_key_value("filament_map", new ConfigOptionInts({1, 2, 3, 4}));
        // Every color has its own nozzle, so nothing is flushed from one into the next.
        std::vector<double> flush(size_t(TOOLHEADS * TOOLHEADS * TOOLHEADS), 0.);
        project.set_key_value("flush_volumes_matrix", new ConfigOptionFloats(flush));
        project.set_key_value("flush_multiplier", new ConfigOptionFloats(std::vector<double>(TOOLHEADS, 1.)));

        // false: every variant of every toolhead goes to Print::apply, which picks the right ones, as Orca's window does.
        DynamicPrintConfig config = PresetBundle::construct_full_config(printer, process, project, filaments, false, std::vector<int>{1, 2, 3, 4});
        config.option<ConfigOptionStrings>("post_process", true)->values.clear();
        config.option<ConfigOptionBool>("gcode_label_objects", true)->value = true;
        config.option<ConfigOptionBool>("exclude_object", true)->value = true;

        // --- The model: an object for each thing, a volume for each of its parts, and an instance for each copy.
        Model model;
        std::vector<ModelObject *> objects;
        for (int i = 0; i < job->part_count; ++i) {
            const quatriq_part &part = job->parts[i];
            if (part.corners == nullptr || part.triangles <= 0) continue;
            if (part.toolhead < 0 || part.toolhead >= TOOLHEADS) throw Problem("A part is set to a toolhead the U1 doesn't have.");
            if (part.object < 0 || part.object >= job->part_count) throw Problem("A part belongs to nothing on the plate.");
            if (size_t(part.object) >= objects.size()) objects.resize(size_t(part.object) + 1, nullptr);
            ModelObject *&object = objects[size_t(part.object)];
            if (object == nullptr) {
                object = model.add_object();
                object->name = part.name && *part.name ? part.name : "Model";
            }
            std::vector<int64_t> kept;
            ModelVolume *volume = object->add_volume(weld(part, kept), ModelVolumeType::MODEL_PART, false);
            volume->name = part.name ? part.name : "";
            volume->config.set("extruder", part.toolhead + 1);
            if (part.paint != nullptr) {
                volume->mmu_segmentation_facets.reserve(int(kept.size()));
                for (size_t t = 0; t < kept.size(); ++t)
                    if (const char *code = part.paint[kept[t]]; code != nullptr && *code) volume->mmu_segmentation_facets.set_triangle_from_string(int(t), code);
                volume->mmu_segmentation_facets.shrink_to_fit();
            }
            if (!tell(1, "Getting ready")) return QUATRIQ_STOPPED;
        }
        if (model.objects.empty()) throw Problem("There's nothing on the plate.");
        if (model.objects.size() == 1 && job->name && *job->name) model.objects.front()->name = job->name;
        for (ModelObject *object : model.objects) {
            object->config.set("extruder", object->volumes.front()->extruder_id());
            object->add_instance();
        }
        for (int i = 0; i < job->copy_count; ++i) {
            const quatriq_copy &c = job->copies[i];
            if (c.object < 0 || size_t(c.object) >= objects.size() || objects[size_t(c.object)] == nullptr) continue;
            objects[size_t(c.object)]->add_instance()->set_offset(Vec3d(c.x, c.y, 0));
        }
        for (ModelObject *object : model.objects) object->ensure_on_bed();
        const auto boxes = [&] {
            std::vector<BoundingBoxf3> all;
            for (const ModelObject *o : model.objects) for (size_t i = 0; i < o->instances.size(); ++i) all.push_back(o->instance_bounding_box(i));
            return all;
        };
        const auto move_all = [&](const Vec3d &by) {
            for (ModelObject *o : model.objects) { for (ModelInstance *i : o->instances) i->set_offset(i->get_offset() + by); o->invalidate_bounding_box(); }
        };
        const auto around = [&] { BoundingBoxf3 all; for (const BoundingBoxf3 &b : boxes()) all.merge(b); return all; };
        // The app centers on 135, 135. The U1's printable square starts at 0.5, 1, so a plate-wide model moves over a hair.
        BoundingBoxf3 box = around();
        const auto nudge = [](double low, double high, double from, double to) { return low < from ? std::min(from - low, to - high) : high > to ? std::max(to - high, from - low) : 0.; };
        const Vec3d over(nudge(box.min.x(), box.max.x(), 0.5, 270.5), nudge(box.min.y(), box.max.y(), 1, 271), 0);
        if (over.norm() > 0) { move_all(over); box = around(); }
        if (box.min.x() < 0.5 - 0.01 || box.min.y() < 1 - 0.01 || box.max.x() > 270.5 + 0.01 || box.max.y() > 271 + 0.01 || box.max.z() > 270.05 + 0.01)
            throw Problem(boxes().size() > 1 ? "It doesn't all fit on the U1's plate." : "The model doesn't fit on the U1's plate.");

        std::set<int> used;
        for (const ModelObject *o : model.objects) for (const ModelVolume *v : o->volumes) for (int e : v->get_extruders()) used.insert(e);
        // Orca lists no bed heat for some filaments on some plates, and only warns. That would print on a cold bed.
        const BedType plate = config.opt_enum<BedType>("curr_bed_type");
        for (int e : used) {
            const auto *heat = config.option<ConfigOptionInts>(get_bed_temp_1st_layer_key(plate));
            if (e < 1 || heat == nullptr || heat->get_at(size_t(e - 1)) > 0) continue;
            const auto *kind = config.option<ConfigOptionStrings>("filament_type");
            const std::string what = kind ? kind->get_at(size_t(e - 1)) : "this filament";
            throw Problem("Orca has no bed temperature for " + what + " on the U1's " + (plate == btPTE ? "textured" : "smooth") + " plate, so the bed would stay cold. Put the " +
                          (plate == btPTE ? "smooth" : "textured") + " plate on, then change the plate in Settings.");
        }
        const bool tower = used.size() > 1 && config.opt_bool("enable_prime_tower");
        std::vector<std::pair<Vec2d, Vec2d>> places;   // the tower's corner, and how far the model moves to make room
        if (tower) {
            const double width = config.opt_float("prime_tower_width"), edge = 4;
            for (const Vec2d &c : tower_places(boxes(), width)) places.push_back({c, Vec2d(0, 0)});
            // A big model in the middle can block every corner. Then it slides right, or toward the front.
            const double right = 15 + width + 15 - box.min.x(), front = 250 - width - 15 - box.max.y();
            if (right > 0 && box.max.x() + right <= 270.5 - edge) places.push_back({Vec2d(15, 250 - width), Vec2d(right, 0)});
            if (front < 0 && box.min.y() + front >= 1 + edge) places.push_back({Vec2d(15, 250 - width), Vec2d(0, front)});
        }
        Vec3d moved = Vec3d::Zero();

        // --- Slice.
        name_tbb_thread_pool_threads_set_locale();   // has to come before the cap below, or it waits forever
        tbb::global_control cap(tbb::global_control::max_allowed_parallelism, size_t(std::max<int32_t>(1, job->threads)));
        Print print;
        print.set_plate_origin(Vec3d::Zero());
        print.is_BBL_printer() = false;
        std::mutex note_turn;
        std::string note;
        print.set_status_callback([&](const PrintBase::SlicingStatus &s) {
            constexpr unsigned warns = PrintBase::SlicingStatus::UPDATE_PRINT_STEP_WARNINGS | PrintBase::SlicingStatus::UPDATE_PRINT_OBJECT_STEP_WARNINGS;
            if ((s.flags & warns) != 0) {
                std::lock_guard<std::mutex> lock(note_turn);
                if (note.empty() && !s.text.empty()) note = s.text;
                return;
            }
            if (s.percent >= 0 && !tell(2 + s.percent * 97 / 100, s.percent < 70 ? "Slicing" : "Writing G-code")) print.cancel();
        });
        std::vector<StringObjectException> warnings;
        StringObjectException wrong;
        const auto check = [&] {
            print.apply(model, config);
            warnings.clear();
            wrong = print.validate(&warnings);
        };
        if (tower) {
            const auto about_tower = [](const StringObjectException &e) { return e.string.find("Prime tower is") != std::string::npos; };
            bool fits = false;
            for (const auto &[at, move] : places) {
                const Vec3d to(move.x(), move.y(), 0);
                move_all(to - moved);
                moved = to;
                config.set_key_value("wipe_tower_x", new ConfigOptionFloats({at.x()}));
                config.set_key_value("wipe_tower_y", new ConfigOptionFloats({at.y()}));
                check();
                fits = !about_tower(wrong) && std::none_of(warnings.begin(), warnings.end(), about_tower);
                if (fits) break;
            }
            if (!fits) throw Problem("There's no room on the plate for the prime tower. Make the model smaller, print fewer, or turn the tower off.");
        } else {
            check();
        }
        if (!wrong.string.empty()) throw Problem(wrong.string);
        if (print.empty()) throw Problem("There's nothing on the plate the U1 can print.");
        for (const StringObjectException &w : warnings) if (note.empty()) note = w.string;
        Model::setExtruderParams(config, TOOLHEADS);
        Model::setPrintSpeedTable(config, print.config());
        print.process();
        if (stopped) return QUATRIQ_STOPPED;

        GCodeProcessorResult out;
        wrote = true;
        print.export_gcode(job->output, &out, nullptr);

        // --- What it'll take.
        const PrintStatistics &stats = print.print_statistics();
        result->seconds = out.print_statistics.modes[size_t(PrintEstimatedStatistics::ETimeMode::Normal)].time;
        result->tool_changes = int32_t(out.print_statistics.total_extruder_changes ? out.print_statistics.total_extruder_changes : stats.total_toolchanges);
        const auto *density = config.option<ConfigOptionFloats>("filament_density");
        for (const auto &[tool, mm3] : out.print_statistics.total_volumes_per_extruder)
            if (tool < TOOLHEADS && density) result->grams[tool] = mm3 * density->get_at(tool) / 1000.;
        for (const PrintObject *o : print.objects()) result->layers = std::max(result->layers, int32_t(o->layer_count()));
        say(*result, note);
        tell(100, "Done");
        return QUATRIQ_OK;
    } catch (const CanceledException &) {
        if (wrote) std::remove(job->output);
        return QUATRIQ_STOPPED;
    } catch (const std::bad_alloc &) {
        say(*result, "The phone ran out of memory. Close other apps, or use thicker layers or less infill.");
    } catch (const std::exception &e) {
        const std::string why = e.what();
        say(*result, why.find("No layers were detected") != std::string::npos ? "There's nothing solid here to print. The model is thinner than one layer or has holes in its surface, so repair it on a computer and open it again." : why);
    } catch (...) {
        say(*result, "Orca's engine stopped without saying why.");
    }
    if (wrote) std::remove(job->output);
    return stopped ? QUATRIQ_STOPPED : QUATRIQ_FAILED;
}
