import math
import os
from mathutils import Vector

import bpy


ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SOURCE_BLEND = os.path.join(ROOT, "Source", "Original", "2Story_Wide_2Doors_Base.blend")
MASTER_BLEND = os.path.join(ROOT, "Source", "Pilot_2Story_Wide_2Doors_Master.blend")
EXPORT_GLB = os.path.join(ROOT, "Export", "Pilot_2Story_Wide_2Doors.glb")

COLLECTIONS = [
    "00_SOURCE_LOCKED",
    "10_BASE_CLEAN",
    "20_WINDOWS",
    "30_DOORS",
    "40_DECALS_AND_DAMAGE",
    "50_VEGETATION",
    "60_STORY_PROPS",
    "70_TIMELINE_LAYERS",
    "80_COLLISION",
    "90_EXPORT",
]

TIMELINES = [
    "TL_DAY_0",
    "TL_DAY_1",
    "TL_WEEK_1",
    "TL_MONTH_1",
    "TL_MONTH_3",
    "TL_YEAR_1",
]


def clear_scene():
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete()
    for collection in list(bpy.context.scene.collection.children):
        bpy.context.scene.collection.children.unlink(collection)
    for collection in list(bpy.data.collections):
        bpy.data.collections.remove(collection)


def make_collection(name, parent=None):
    collection = bpy.data.collections.new(name)
    if parent is None:
        bpy.context.scene.collection.children.link(collection)
    else:
        parent.children.link(collection)
    return collection


def link_only(obj, collection):
    for existing in list(obj.users_collection):
        existing.objects.unlink(obj)
    collection.objects.link(obj)


def make_mat(name, color, roughness=0.82, metallic=0.0, alpha=1.0):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    mat.diffuse_color = color
    bsdf = mat.node_tree.nodes.get("Principled BSDF")
    if bsdf:
        bsdf.inputs["Base Color"].default_value = color
        bsdf.inputs["Roughness"].default_value = roughness
        bsdf.inputs["Metallic"].default_value = metallic
        bsdf.inputs["Alpha"].default_value = alpha
    if alpha < 1.0:
        mat.blend_method = "BLEND"
        mat.use_screen_refraction = True
    return mat


def append_source_objects():
    with bpy.data.libraries.load(SOURCE_BLEND, link=False) as (data_from, data_to):
        data_to.objects = [name for name in data_from.objects]
    return [obj for obj in data_to.objects if obj is not None]


def object_bounds(objects):
    points = []
    for obj in objects:
        if obj.type != "MESH":
            continue
        for corner in obj.bound_box:
            points.append(obj.matrix_world @ Vector(corner))
    if not points:
        return Vector((-4, 0, -4)), Vector((4, 4, 4))
    min_v = Vector((min(p.x for p in points), min(p.y for p in points), min(p.z for p in points)))
    max_v = Vector((max(p.x for p in points), max(p.y for p in points), max(p.z for p in points)))
    return min_v, max_v


def cube_obj(name, location, scale, mat, collection, display_type="TEXTURED"):
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=location)
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = scale
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if mat:
        obj.data.materials.append(mat)
    obj.display_type = display_type
    link_only(obj, collection)
    return obj


def apply_rotation_scale(obj):
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)


def door_leaf_obj(name, center_x, y, z, width, height, depth, mat, collection, open_angle=0.0, hinge_side="left"):
    hinge_offset = -width * 0.5 if hinge_side == "left" else width * 0.5
    hinge_x = center_x + hinge_offset
    bpy.ops.mesh.primitive_cube_add(size=1.0, location=(0, 0, 0))
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = (width, height, depth)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    mesh_offset = width * 0.5 if hinge_side == "left" else -width * 0.5
    for vert in obj.data.vertices:
        vert.co.x += mesh_offset
    obj.location = (hinge_x, y, z)
    obj.rotation_euler[1] = math.radians(open_angle)
    obj["hinge_side"] = hinge_side
    obj["pivot_role"] = "door_hinge"
    if mat:
        obj.data.materials.append(mat)
    link_only(obj, collection)
    return obj


def plane_obj(name, location, scale, mat, collection, rotation=(0, 0, 0)):
    bpy.ops.mesh.primitive_plane_add(size=1.0, location=location, rotation=rotation)
    obj = bpy.context.object
    obj.name = name
    obj.scale = scale
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if mat:
        obj.data.materials.append(mat)
    link_only(obj, collection)
    return obj


def add_bevel_and_normals(obj):
    if obj.type != "MESH":
        return
    bevel = obj.modifiers.new("BEVEL_small_visible_edges", "BEVEL")
    bevel.width = 0.025
    bevel.segments = 1
    bevel.affect = "EDGES"
    normal = obj.modifiers.new("WEIGHTED_NORMAL", "WEIGHTED_NORMAL")
    normal.keep_sharp = True


def duplicate_mesh_objects(objects, collection, material):
    duplicates = []
    for src in objects:
        if src.type != "MESH":
            continue
        dup = src.copy()
        dup.data = src.data.copy()
        dup.name = src.name.replace("SRC_", "BASE_CLEAN_")
        dup.data.materials.clear()
        dup.data.materials.append(material)
        bpy.context.scene.collection.objects.link(dup)
        link_only(dup, collection)
        apply_rotation_scale(dup)
        add_bevel_and_normals(dup)
        duplicates.append(dup)
    return duplicates


def make_window_state(name, x, y, mats, collection, dirty=False, cracked=False, broken=False, boards=0, dark=False):
    frame = cube_obj(f"{name}_Frame", (x, y, -0.04), (0.92, 1.18, 0.05), mats["MAT_Trim_DirtyWhite"], collection)
    glass_mat = mats["MAT_Glass_Dirty"] if dirty or dark or cracked or broken else mats["MAT_Glass_Clean"]
    glass_width = 0.30 if broken else 0.72
    glass_x = x - 0.12 if broken else x
    glass = cube_obj(f"{name}_Glass", (glass_x, y, -0.075), (glass_width, 0.92, 0.025), glass_mat, collection)
    if broken:
        glass["state_note"] = "broken_partial_insert"
    if cracked:
        for idx, dx in enumerate([-0.14, 0.04, 0.16]):
            crack = cube_obj(f"{name}_Crack_{idx+1}", (x + dx, y + 0.03 * idx, -0.095), (0.018, 0.72 - idx * 0.12, 0.012), mats["MAT_Decal_Charcoal"], collection)
            crack.rotation_euler[2] = math.radians(18 - idx * 22)
            apply_rotation_scale(crack)
    for idx in range(boards):
        board = cube_obj(f"{name}_Board_{idx+1}", (x, y - 0.28 + idx * 0.28, -0.12), (0.98, 0.12, 0.08), mats["MAT_Door_Faded"], collection)
        board.rotation_euler[2] = math.radians(-5 + idx * 5)
        apply_rotation_scale(board)
    return frame


def make_door_state(name, x, y, mats, collection, open_angle=0, forced=False, chained=False, barricades=0):
    door = door_leaf_obj(f"{name}_Leaf", x, y, -0.08, 0.82, 1.88, 0.08, mats["MAT_Door_Faded"], collection, open_angle, "left")
    if forced:
        scar = cube_obj(f"{name}_Forced_Splinter", (x + 0.28, y + 0.08, -0.14), (0.12, 0.62, 0.035), mats["MAT_Decal_RustOrange"], collection)
        scar.rotation_euler[2] = math.radians(-8)
        apply_rotation_scale(scar)
    if chained:
        cube_obj(f"{name}_Chain_Bar", (x, y + 0.24, -0.16), (0.92, 0.045, 0.045), mats["MAT_Metal_Dark"], collection)
    for idx in range(barricades):
        board = cube_obj(f"{name}_Barricade_{idx+1}", (x, y - 0.36 + idx * 0.34, -0.18), (1.06, 0.13, 0.09), mats["MAT_Door_Faded"], collection)
        board.rotation_euler[2] = math.radians(8 - idx * 6)
        apply_rotation_scale(board)
    return door


def make_decal(name, x, y, z, mats, collection, kind="grime", sx=0.8, sy=0.35):
    mat = {
        "grime": mats["MAT_Foundation_Grime"],
        "rust": mats["MAT_Decal_RustOrange"],
        "soot": mats["MAT_Decal_Charcoal"],
        "moss": mats["MAT_Moss_Green"],
        "graffiti": mats["MAT_Decal_FadedYellow"],
    }.get(kind, mats["MAT_Foundation_Grime"])
    return cube_obj(name, (x, y, z), (sx, sy, 0.018), mat, collection)


def make_prop(name, x, y, z, mats, collection):
    if name == "PROP_PoliceTape":
        tape = cube_obj(name, (x, y, z), (2.2, 0.055, 0.035), mats["MAT_Decal_FadedYellow"], collection)
        return tape
    if name == "PROP_TrashPile":
        base = cube_obj(name, (x, y, z), (0.85, 0.32, 0.55), mats["MAT_Decal_Charcoal"], collection)
        for idx, dx in enumerate([-0.28, 0.0, 0.24]):
            cube_obj(f"{name}_Bag_{idx+1}", (x + dx, y + 0.16, z + 0.06 * idx), (0.28, 0.22, 0.34), mats["MAT_Decal_Charcoal"], collection)
        return base
    if name == "PROP_PlywoodStack":
        for idx in range(4):
            cube_obj(f"{name}_{idx+1}", (x, y + idx * 0.04, z), (1.1, 0.035, 0.48), mats["MAT_Door_Faded"], collection)
        return None
    if name == "PROP_Generator":
        base = cube_obj(name, (x, y, z), (0.7, 0.42, 0.55), mats["MAT_Metal_Dark"], collection)
        cube_obj(f"{name}_Handle", (x, y + 0.28, z), (0.82, 0.08, 0.64), mats["MAT_Decal_Charcoal"], collection)
        return base
    if name == "PROP_RainBarrel":
        bpy.ops.mesh.primitive_cylinder_add(vertices=16, radius=0.34, depth=0.75, location=(x, y, z))
        obj = bpy.context.object
        obj.name = name
        obj.data.materials.append(mats["MAT_Metal_Dark"])
        link_only(obj, collection)
        return obj
    if name == "PROP_RooftopPlanter":
        planter = cube_obj(name, (x, y, z), (1.1, 0.28, 0.42), mats["MAT_Door_Faded"], collection)
        cube_obj(f"{name}_Soil", (x, y + 0.17, z), (1.0, 0.06, 0.34), mats["MAT_Foundation_Grime"], collection)
        return planter
    if name == "PROP_SandbagShort":
        for idx in range(3):
            cube_obj(f"{name}_{idx+1}", (x - 0.34 + idx * 0.34, y, z), (0.3, 0.18, 0.42), mats["MAT_Foundation_Grime"], collection)
        return None
    if name == "PROP_TarpBundle":
        return cube_obj(name, (x, y, z), (0.95, 0.18, 0.62), mats["MAT_Roof_Cold"], collection)
    return cube_obj(name, (x, y, z), (0.5, 0.5, 0.5), mats["MAT_Concrete_Cold"], collection)


def instance_to_collection(name, source_obj, target_collection, location, rotation=(0, 0, 0)):
    obj = source_obj.copy()
    obj.data = source_obj.data
    obj.name = name
    obj.location = location
    obj.rotation_euler = rotation
    bpy.context.scene.collection.objects.link(obj)
    link_only(obj, target_collection)
    return obj


def export_selected(export_collection, source_locked):
    for obj in bpy.context.scene.objects:
        obj.select_set(False)
    for obj in export_collection.all_objects:
        if not any(col == source_locked for col in obj.users_collection):
            obj.select_set(True)
    bpy.ops.export_scene.gltf(
        filepath=EXPORT_GLB,
        export_format="GLB",
        use_selection=True,
        export_apply=True,
        export_yup=True,
    )


def mesh_signature(obj):
    if obj.type != "MESH" or obj.name.startswith("SRC_") or obj.name.startswith("COL_"):
        return None
    if obj.name.startswith("DAY0_2Story_Wide_2Doors_Base"):
        return None
    mat_names = tuple(slot.material.name if slot.material else "" for slot in obj.material_slots)
    verts = []
    for vert in obj.data.vertices:
        verts.append((round(vert.co.x, 4), round(vert.co.y, 4), round(vert.co.z, 4)))
    verts.sort()
    poly_sizes = tuple(sorted(len(poly.vertices) for poly in obj.data.polygons))
    return (mat_names, tuple(verts), poly_sizes)


def link_duplicate_mesh_data():
    by_signature = {}
    linked = []
    for obj in bpy.data.objects:
        sig = mesh_signature(obj)
        if sig is None:
            continue
        if sig not in by_signature:
            by_signature[sig] = obj
            continue
        source = by_signature[sig]
        obj.data = source.data
        obj["linked_mesh_source"] = source.name
        linked.append((obj.name, source.name))
    return linked


def main():
    clear_scene()
    collections = {name: make_collection(name) for name in COLLECTIONS}
    timeline_root = collections["70_TIMELINE_LAYERS"]
    timeline_cols = {name: make_collection(name, timeline_root) for name in TIMELINES}

    mats = {
        "MAT_Concrete_Cold": make_mat("MAT_Concrete_Cold", (0.43, 0.48, 0.51, 1.0), 0.88),
        "MAT_Trim_DirtyWhite": make_mat("MAT_Trim_DirtyWhite", (0.72, 0.71, 0.66, 1.0), 0.84),
        "MAT_Metal_Dark": make_mat("MAT_Metal_Dark", (0.08, 0.09, 0.09, 1.0), 0.64, 0.2),
        "MAT_Glass_Dirty": make_mat("MAT_Glass_Dirty", (0.08, 0.12, 0.13, 0.55), 0.38, 0.0, 0.55),
        "MAT_Glass_Clean": make_mat("MAT_Glass_Clean", (0.13, 0.17, 0.18, 0.44), 0.28, 0.0, 0.44),
        "MAT_Roof_Cold": make_mat("MAT_Roof_Cold", (0.18, 0.22, 0.25, 1.0), 0.82),
        "MAT_Door_Faded": make_mat("MAT_Door_Faded", (0.47, 0.38, 0.27, 1.0), 0.86),
        "MAT_Foundation_Grime": make_mat("MAT_Foundation_Grime", (0.20, 0.22, 0.21, 1.0), 0.93),
        "MAT_Moss_Green": make_mat("MAT_Moss_Green", (0.19, 0.28, 0.16, 1.0), 0.92),
        "MAT_Pine_Green": make_mat("MAT_Pine_Green", (0.08, 0.18, 0.13, 1.0), 0.9),
        "MAT_Decal_RustOrange": make_mat("MAT_Decal_RustOrange", (0.48, 0.19, 0.08, 1.0), 0.9),
        "MAT_Decal_FadedYellow": make_mat("MAT_Decal_FadedYellow", (0.79, 0.65, 0.22, 1.0), 0.78),
        "MAT_Decal_Charcoal": make_mat("MAT_Decal_Charcoal", (0.03, 0.035, 0.035, 1.0), 0.89),
    }

    source_objects = append_source_objects()
    for obj in source_objects:
        obj.name = "SRC_" + obj.name
        link_only(obj, collections["00_SOURCE_LOCKED"])
        obj.hide_viewport = True
        obj.hide_render = True
    collections["00_SOURCE_LOCKED"].hide_render = True

    min_v, max_v = object_bounds(source_objects)
    center = (min_v + max_v) * 0.5
    size = max_v - min_v
    for obj in source_objects:
        obj.location.y -= min_v.y

    clean_objects = duplicate_mesh_objects(source_objects, collections["10_BASE_CLEAN"], mats["MAT_Concrete_Cold"])
    for obj in clean_objects:
        obj.location.y -= min_v.y
        obj.name = obj.name.replace("2Story_Wide_2Doors_Base", "DAY0_2Story_Wide_2Doors_Base")

    # Broad painterly material bands as modular overlays, not destructive texture edits.
    width = max(size.x, 6.0)
    depth = max(size.z, 5.0)
    height = max(size.y, 5.0)
    front_z = min_v.z - 0.03
    back_z = max_v.z + 0.03
    left_x = min_v.x - 0.03
    right_x = max_v.x + 0.03
    base_y = 0.08

    foundation = cube_obj("DAY0_Foundation_Grime_Band", (center.x, base_y + 0.18, front_z), (width, 0.36, 0.035), mats["MAT_Foundation_Grime"], collections["10_BASE_CLEAN"])
    trim = cube_obj("DAY0_DirtyWhite_Trim_Line", (center.x, base_y + height * 0.53, front_z), (width, 0.12, 0.035), mats["MAT_Trim_DirtyWhite"], collections["10_BASE_CLEAN"])
    roof_wear = cube_obj("DAY0_Roof_Cold_Read", (center.x, base_y + height * 0.95, center.z), (width * 0.8, 0.08, depth * 0.9), mats["MAT_Roof_Cold"], collections["10_BASE_CLEAN"])

    # Reusable kits near origin, hidden from render but kept named and reusable.
    kit_x = right_x + 2.0
    make_window_state("WIN_Clean", kit_x, 1.2, mats, collections["20_WINDOWS"])
    make_window_state("WIN_Dirty", kit_x + 1.3, 1.2, mats, collections["20_WINDOWS"], dirty=True)
    make_window_state("WIN_Cracked", kit_x + 2.6, 1.2, mats, collections["20_WINDOWS"], dirty=True, cracked=True)
    make_window_state("WIN_Broken", kit_x + 3.9, 1.2, mats, collections["20_WINDOWS"], dirty=True, broken=True)
    make_window_state("WIN_Boarded_Partial", kit_x + 5.2, 1.2, mats, collections["20_WINDOWS"], dirty=True, boards=2)
    make_window_state("WIN_Boarded_Full", kit_x + 6.5, 1.2, mats, collections["20_WINDOWS"], dirty=True, boards=4)
    make_window_state("WIN_DarkInterior", kit_x + 7.8, 1.2, mats, collections["20_WINDOWS"], dirty=True, dark=True)

    make_door_state("DOOR_Clean", kit_x, 0.9, mats, collections["30_DOORS"])
    make_door_state("DOOR_Open", kit_x + 1.1, 0.9, mats, collections["30_DOORS"], open_angle=62)
    make_door_state("DOOR_Forced", kit_x + 2.2, 0.9, mats, collections["30_DOORS"], open_angle=15, forced=True)
    make_door_state("DOOR_Chained", kit_x + 3.3, 0.9, mats, collections["30_DOORS"], chained=True)
    make_door_state("DOOR_Barricaded", kit_x + 4.4, 0.9, mats, collections["30_DOORS"], barricades=3)

    decal_defs = [
        ("DEC_RainStreak_Light", "grime", 0.25, 1.1),
        ("DEC_RainStreak_Heavy", "grime", 0.38, 1.7),
        ("DEC_FoundationGrime", "grime", 1.1, 0.22),
        ("DEC_Crack_Small", "soot", 0.05, 0.55),
        ("DEC_Crack_Medium", "soot", 0.07, 0.95),
        ("DEC_RustStreak", "rust", 0.08, 0.72),
        ("DEC_Soot", "soot", 0.85, 0.38),
        ("DEC_Graffiti_Placeholder", "graffiti", 0.95, 0.28),
    ]
    for idx, (name, kind, sx, sy) in enumerate(decal_defs):
        make_decal(name, kit_x + idx * 0.7, 2.9, -0.12, mats, collections["40_DECALS_AND_DAMAGE"], kind, sx, sy)

    veg_defs = [
        ("VEG_GrassCrack", "MAT_Pine_Green", (0.18, 0.42, 0.18)),
        ("VEG_MossPatch", "MAT_Moss_Green", (0.55, 0.06, 0.38)),
        ("VEG_IvyLight", "MAT_Pine_Green", (0.26, 1.0, 0.05)),
        ("VEG_IvyHeavy", "MAT_Pine_Green", (0.42, 1.9, 0.06)),
    ]
    for idx, (name, mat_name, scale) in enumerate(veg_defs):
        cube_obj(name, (kit_x + idx * 0.75, 0.35 + idx * 0.15, 1.25), scale, mats[mat_name], collections["50_VEGETATION"])

    prop_names = [
        "PROP_PoliceTape",
        "PROP_TrashPile",
        "PROP_PlywoodStack",
        "PROP_Generator",
        "PROP_RainBarrel",
        "PROP_RooftopPlanter",
        "PROP_SandbagShort",
        "PROP_TarpBundle",
    ]
    for idx, name in enumerate(prop_names):
        make_prop(name, kit_x + idx * 1.2, 0.55, 2.4, mats, collections["60_STORY_PROPS"])

    # Timeline layers use named modular duplicates/instances.
    front_y0 = 0.45
    door_y = 1.05
    second_y = 3.4
    win_positions = [center.x - width * 0.32, center.x, center.x + width * 0.32]

    make_window_state("DAY0_WIN_Clean_A", win_positions[0], second_y, mats, timeline_cols["TL_DAY_0"])
    make_window_state("DAY0_WIN_Clean_B", win_positions[1], second_y, mats, timeline_cols["TL_DAY_0"])
    make_window_state("DAY0_WIN_Clean_C", win_positions[2], second_y, mats, timeline_cols["TL_DAY_0"])
    make_door_state("DAY0_DOOR_Clean_A", center.x - 0.85, door_y, mats, timeline_cols["TL_DAY_0"])
    make_door_state("DAY0_DOOR_Clean_B", center.x + 0.85, door_y, mats, timeline_cols["TL_DAY_0"])

    make_door_state("DAY1_DOOR_Forced_Looted", center.x + 0.85, door_y, mats, timeline_cols["TL_DAY_1"], open_angle=18, forced=True)
    make_window_state("DAY1_WIN_Cracked", win_positions[0], second_y, mats, timeline_cols["TL_DAY_1"], dirty=True, cracked=True)
    make_prop("PROP_PoliceTape", center.x, 1.45, front_z - 0.22, mats, timeline_cols["TL_DAY_1"])
    make_prop("PROP_TrashPile", center.x - 1.7, 0.35, front_z - 0.35, mats, timeline_cols["TL_DAY_1"])
    make_prop("PROP_SandbagShort", center.x - 0.85, 0.35, front_z - 0.22, mats, timeline_cols["TL_DAY_1"])

    for idx, x in enumerate(win_positions):
        make_window_state(f"WEEK1_WIN_Broken_Ground_{idx+1}", x, 1.9, mats, timeline_cols["TL_WEEK_1"], dirty=True, broken=idx != 1, boards=1 if idx == 1 else 0)
    make_door_state("WEEK1_DOOR_Barricaded_Entrance", center.x - 0.85, door_y, mats, timeline_cols["TL_WEEK_1"], barricades=3)
    make_prop("PROP_TrashPile", center.x + 2.1, 0.35, front_z - 0.35, mats, timeline_cols["TL_WEEK_1"])
    make_decal("WEEK1_DEC_Soot_Looting", center.x + 1.2, 2.2, front_z - 0.12, mats, timeline_cols["TL_WEEK_1"], "soot", 0.9, 0.42)

    make_decal("MONTH1_DEC_FoundationGrime", center.x, 0.58, front_z - 0.12, mats, timeline_cols["TL_MONTH_1"], "grime", width * 0.75, 0.24)
    make_decal("MONTH1_DEC_RustStreak_Drain", right_x - 0.45, 2.7, front_z - 0.13, mats, timeline_cols["TL_MONTH_1"], "rust", 0.08, 0.95)
    make_decal("MONTH1_DEC_Graffiti_Placeholder", center.x - 1.4, 1.7, front_z - 0.13, mats, timeline_cols["TL_MONTH_1"], "graffiti", 1.05, 0.28)
    make_prop("PROP_RainBarrel", left_x + 0.45, 0.45, front_z - 0.35, mats, timeline_cols["TL_MONTH_1"])
    make_prop("PROP_Generator", right_x - 0.8, 0.55, front_z - 0.38, mats, timeline_cols["TL_MONTH_1"])
    cube_obj("MONTH1_VEG_MossPatch_Foundation", (center.x + 1.6, 0.38, front_z - 0.12), (0.85, 0.08, 0.16), mats["MAT_Moss_Green"], timeline_cols["TL_MONTH_1"])

    make_decal("MONTH3_DEC_RainStreak_Heavy_A", left_x + 0.6, 3.1, front_z - 0.14, mats, timeline_cols["TL_MONTH_3"], "grime", 0.28, 1.5)
    make_decal("MONTH3_DEC_RainStreak_Heavy_B", right_x - 0.6, 3.5, front_z - 0.14, mats, timeline_cols["TL_MONTH_3"], "grime", 0.34, 1.8)
    cube_obj("MONTH3_VEG_IvyLight_FacadeEdge", (left_x + 0.1, 2.5, front_z - 0.17), (0.28, 2.1, 0.08), mats["MAT_Pine_Green"], timeline_cols["TL_MONTH_3"])
    make_prop("PROP_RooftopPlanter", center.x - 1.2, height + 0.18, center.z, mats, timeline_cols["TL_MONTH_3"])
    make_prop("PROP_TarpBundle", center.x + 1.0, height + 0.16, center.z + 0.4, mats, timeline_cols["TL_MONTH_3"])
    cube_obj("MONTH3_Awning_Damaged_Variant", (center.x + 1.3, 2.25, front_z - 0.32), (1.15, 0.1, 0.58), mats["MAT_Roof_Cold"], timeline_cols["TL_MONTH_3"])

    cube_obj("YEAR1_VEG_IvyHeavy_LeftFacade", (left_x + 0.12, 2.9, front_z - 0.18), (0.5, 3.4, 0.1), mats["MAT_Pine_Green"], timeline_cols["TL_YEAR_1"])
    cube_obj("YEAR1_VEG_MossHeavy_Foundation", (center.x, 0.42, front_z - 0.18), (width * 0.84, 0.12, 0.22), mats["MAT_Moss_Green"], timeline_cols["TL_YEAR_1"])
    make_window_state("YEAR1_WIN_BoardedFull_A", win_positions[0], 1.9, mats, timeline_cols["TL_YEAR_1"], dirty=True, boards=4)
    make_window_state("YEAR1_WIN_BrokenDark_B", win_positions[1], 1.9, mats, timeline_cols["TL_YEAR_1"], dirty=True, broken=True, dark=True)
    make_prop("PROP_PlywoodStack", center.x + 2.0, 0.35, front_z - 0.32, mats, timeline_cols["TL_YEAR_1"])
    make_prop("PROP_RainBarrel", center.x + 1.9, height + 0.28, center.z + 0.2, mats, timeline_cols["TL_YEAR_1"])
    cube_obj("YEAR1_PavementVegetation_CrackLine", (center.x - 1.2, 0.12, front_z - 0.62), (1.9, 0.1, 0.12), mats["MAT_Pine_Green"], timeline_cols["TL_YEAR_1"])

    # Low-cost collision placeholders.
    cube_obj("COL_BuildingShell", (center.x, height * 0.5, center.z), (width, height, depth), None, collections["80_COLLISION"], "WIRE")
    cube_obj("COL_Stair_Front", (center.x, 0.28, front_z - 0.72), (2.6, 0.56, 1.15), None, collections["80_COLLISION"], "WIRE")
    cube_obj("COL_Door_A", (center.x - 0.85, 1.0, front_z - 0.1), (0.92, 2.0, 0.18), None, collections["80_COLLISION"], "WIRE")
    cube_obj("COL_Door_B", (center.x + 0.85, 1.0, front_z - 0.1), (0.92, 2.0, 0.18), None, collections["80_COLLISION"], "WIRE")

    # Export collection links the clean base plus all modular timeline layers and collisions.
    export_col = collections["90_EXPORT"]
    for source_col_name in ["10_BASE_CLEAN", "70_TIMELINE_LAYERS", "80_COLLISION"]:
        for obj in collections[source_col_name].all_objects:
            try:
                export_col.objects.link(obj)
            except RuntimeError:
                pass

    linked = link_duplicate_mesh_data()
    bpy.context.scene["linked_mesh_instance_count"] = len(linked)
    bpy.context.scene["linked_mesh_instance_pairs"] = "; ".join("%s -> %s" % pair for pair in linked[:60])

    bpy.ops.wm.save_as_mainfile(filepath=MASTER_BLEND)
    export_selected(export_col, collections["00_SOURCE_LOCKED"])


if __name__ == "__main__":
    main()
