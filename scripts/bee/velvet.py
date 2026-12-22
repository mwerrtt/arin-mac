"""Run from project root with blender -b scripts/bee/Biz.blend -P scripts/bee/velvet.py"""
import bpy as b
from math import sin,cos,pi,sqrt
from mathutils import Vector
from random import Random
from pathlib import Path
import sys

out=Path.cwd()/'dist'/'Biz-B'
(out/'frames').mkdir(parents=True,exist_ok=True)
s=b.context.scene
b.context.preferences.filepaths.save_version=0
s.frame_set(1)
s.cycles.samples=40
s.cycles.transparent_max_bounces=12
s.cycles.max_bounces=5
s.camera.data.ortho_scale=4.85
rng=Random(518)
def finish(mat, color, roughness):
    p=mat.node_tree.nodes.get("Principled BSDF")
    p.inputs['Base Color'].default_value=(*color,1)
    p.inputs['Roughness'].default_value=roughness
    return p
# Thin, cool glass with grazing reflections and an optically clear core.
opal=b.data.materials['Opal']
nodes=opal.node_tree.nodes
link=opal.node_tree.links.new
coat=finish(opal,(.32,.71,.98),.105)
coat.inputs['Alpha'].default_value=1
coat.inputs['Coat Weight'].default_value=.8
coat.inputs['Coat Roughness'].default_value= .08
coat.inputs['Thin Film Thickness'].default_value=320
facing=nodes.new("ShaderNodeLayerWeight")
curve=nodes.new("ShaderNodeMapRange")
curve.inputs['To Min'].default_value= .118
curve.inputs['To Max'].default_value=.55
mix=nodes.new('ShaderNodeMixShader')
falloff=nodes.new('ShaderNodeMath')
falloff.operation='POWER'
falloff.inputs[1].default_value=1.3
link(facing.outputs['Facing'],falloff.inputs[0])
link(falloff.outputs[0],curve.inputs[0])
link(curve.outputs[0],mix.inputs[0])
link(nodes.new('ShaderNodeBsdfTransparent').outputs[0],mix.inputs[1])
link(coat.outputs[0],mix.inputs[2])
link(curve.outputs[0],coat.inputs['Alpha'])
link(coat.outputs[0],nodes.get('Material Output').inputs[0])
nodes.remove(mix)
finish(b.data.materials['Silver'],(.62,.84,1),.16)
finish(b.data.materials['Apricot'],(1,.15,.08),.63)
finish(b.data.materials['Sunflower'],(1,.49,.006),.66)
finish(b.data.materials['Obsidian'],(.021,.006,.002),.11)
for o in b.data.objects:
    tag=o.name.split('.')[0]
    if tag=='Eye': o.scale=(.16,.104,.207)
    if tag=='Catchlight':
        o.scale=(.045,.024,.046)
        o.location=(-.041,-.093,.073)
    if tag=='Freckle': o.location=(.041,-.097,-.057)
    if tag=='Cheek':
        o.location.z-=.026
        o.scale=(.156,.039,.092)
    if tag=='Tip': o.scale=(.112,)*3
    if tag=='Membrane': o.scale.y=.092
    if tag=='Rim' and o.type=='CURVE': o.data.bevel_depth=.017
    if tag=='Vein': o.data.bevel_depth=.009
    if tag=='Smile':
        o.location.y=-.016
        for pt in o.data.splines[0].bezier_points:
            pt.handle_left_type=pt.handle_right_type='AUTO'
        o.data.bevel_depth=.024
    if tag=='Head': o.scale=(1.04,1.04,1.04)
    if tag=='Blink': o.location.z-=.022
# Small pearly specular glints along the curved membrane.
pearl=b.data.materials['Silver'].copy()
finish(pearl,(.9,.98,1),.09).inputs['Alpha'].default_value=.49
for wing in [o for o in b.data.objects if o.name.startswith('Membrane')]:
    for k in [0,1]:
        b.ops.mesh.primitive_uv_sphere_add(segments=20,ring_count=10)
        glint=b.context.object
        glint.parent=wing
        glint.name="Glass glint"
        glint.location=(-.56+.17*k,-.74,.36+.3*k)
        glint.rotation_euler.y=.22
        glint.scale=(.057 if k==0 else .04,.052,.23 if k==0 else .042)
        glint.data.materials.append(pearl)
# Tapered tufts follow the animated head and abdomen in local coordinates.
def pile(parent, count, face):
    verts=[]; tris=[]; colors=[]
    for j in range(count):
        z=rng.uniform(-1,1)
        a=rng.random()*2*pi
        r=sqrt(1-z*z)
        n=Vector((r*cos(a),r*sin(a),z))
        direction=Vector((rng.uniform(-.5,.5),.7,rng.uniform(-.38,.38)))
        tangent=direction-n*direction.dot(n)
        softness=max(.12,min(1,(n.y+.83)*1.65)) if face else 1
        height=rng.uniform(.027,.075)*softness*(.49 if face else .94)
        base=n*.993
        tip=n*(1+height)+tangent*height*.69
        width=n.cross(Vector((cos(a+j),sin(a+j),.1))).normalized()*.006
        k=len(verts)
        verts.extend([base-width,base+width,tip])
        tris.append((k,k+1,k+2))
        dark=not face and (-.47<n.y<-.1 or .27<n.y<.66)
        colors.append((2 if dark else 0)+int(rng.random()<.24))
    mesh=b.data.meshes.new('Velvet')
    mesh.from_pydata(verts,[],tris)
    for idx,color in enumerate([(1,.50,.016),(1,.66,.082),(.059,.021,.007),(.105,.045,.016)]):
        mat=b.data.materials['Sunflower'].copy()
        p=finish(mat,color,.85)
        p.inputs['Sheen Weight'].default_value=.16
        mesh.materials.append(mat)
    mesh.polygons.foreach_set("material_index",colors)
    mesh.update()
    fur=b.data.objects.new("Peach fuzz" if face else "Velvet coat",mesh)
    s.collection.objects.link(fur)
    fur.parent=b.data.objects[parent]
pile('Striped thorax',32000,False)
pile('Face',30000,True)
s.render.resolution_x=s.render.resolution_y=768
b.ops.wm.save_as_mainfile(filepath=str(out/'Biz-Velvet.blend'),compress=True)
def render(frame,path,res,samples):
    s.frame_set(frame)
    s.cycles.samples=samples
    s.render.resolution_x=s.render.resolution_y=res
    s.render.filepath=str(path)+'.png'
    b.ops.render.render(write_still=True)
if 'clips' in sys.argv:
    for i,name in enumerate(('scan','sweep','wait','joy')):
        for f in range(16):
            render(i*16+f+1,out/'frames'/(name+str(f)),192 if i else 384,32)
else:
    for i in range(4): render(i*16+1,out/('pose'+str(i)),560,32)
