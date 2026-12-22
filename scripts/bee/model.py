"""From project root: blender -b -t 6 -P scripts/bee/model.py -- render"""
import bpy as b, math, sys, os
from math import pi,sin,cos
from mathutils import Vector
b.ops.wm.read_factory_settings(use_empty=True)
scene=b.context.scene
scene.render.engine='CYCLES'
scene.cycles.samples=40
scene.cycles.use_denoising=True
scene.cycles.max_bounces=3
scene.render.film_transparent=True
scene.render.image_settings.color_mode='RGBA'
scene.render.resolution_percentage=100
scene.render.fps=16
scene.view_settings.view_transform='AgX'
scene.view_settings.look='AgX - Medium High Contrast'
scene.world=b.data.worlds.new("Skylight")
scene.world.color=(.42,.49,.68)
b.context.preferences.filepaths.save_version=0
def paint(name,c,rough=.41,alpha=1):
    m=b.data.materials.new(name)
    m.use_nodes=True
    shader=m.node_tree.nodes.get('Principled BSDF')
    shader.inputs['Base Color'].default_value=(*c,1)
    shader.inputs['Roughness'].default_value=rough
    shader.inputs['Alpha'].default_value=alpha
    m.diffuse_color=(*c,alpha)
    return m
yellow=paint("Sunflower",(1,.478,.012))
espresso=paint("Cocoa",(.052,.019,.008))
pupil=paint("Obsidian",(.014,.004,.002),.16)
white=paint("Pearl",(1,1,1))
blush=paint("Apricot",(1,.18,.04))
glass=paint("Opal",(.47,.81,1),.18,.25)
vein=paint("Silver",(.89,.95,1),.29,.65)
brass=paint("Bronze",(.52,.195,.038),.28)
straw=paint("Straw",(1,.63,.13))
honey=paint("Honey",(1,.32,.008),.18)
def attach(o,name,p,loc,m=None):
    o.name=name
    o.parent=p
    o.location=loc
    if m:
        o.data.materials.append(m)
        for f in o.data.polygons: f.use_smooth=True
    return o
def joint(name,p=None,loc=(0,0,0)):
    o=b.data.objects.new(name,None)
    scene.collection.objects.link(o)
    o.empty_display_size=.09
    return attach(o,name,p,loc)
def egg(name,p,loc,scale,m):
    b.ops.mesh.primitive_uv_sphere_add(segments=32,ring_count=20)
    o=attach(b.context.object,name,p,loc,m)
    o.scale=scale
    return o
def thread(name,p,pts,r,m):
    data=b.data.curves.new(name,'CURVE')
    data.dimensions='3D'
    data.bevel_depth=r
    data.bevel_resolution=3
    data.use_fill_caps=True
    s=data.splines.new('BEZIER')
    s.bezier_points.add(len(pts)-1)
    for point,v in zip(s.bezier_points,pts):
        point.co=v
        point.handle_left_type=point.handle_right_type='AUTO'
    o=b.data.objects.new(name,data)
    scene.collection.objects.link(o)
    o.data.materials.append(m)
    return attach(o,name,p,(0,0,0))
def cone(name,p,loc,a,d,h,m,bevel=.02):
    b.ops.mesh.primitive_cone_add(vertices=40,radius1=a,radius2=d,depth=h)
    o=attach(b.context.object,name,p,loc,m)
    mod=o.modifiers.new("Soft edges",'BEVEL')
    mod.width=bevel
    mod.segments=3
    return o
root=joint("Bız")
body=egg("Striped thorax",root,(0,.16,-.36),(.72,1.02,.72),yellow)
body.rotation_euler.x=-.48
stripe=yellow.copy()
stripe.name="Cocoa stripes"
body.data.materials[0]=stripe
nodes=stripe.node_tree.nodes
link=stripe.node_tree.links.new
coords=nodes.new("ShaderNodeTexCoord")
split=nodes.new("ShaderNodeSeparateXYZ")
ramp=nodes.new("ShaderNodeValToRGB")
ramp.color_ramp.interpolation='CONSTANT'
ramp.color_ramp.elements[0].color=yellow.diffuse_color
for pos,mat in [(.265,espresso),(.45,yellow),(.635,espresso),(.83,yellow)]:
    ramp.color_ramp.elements.new(pos).color=mat.diffuse_color
link(coords.outputs["Generated"],split.inputs[0])
link(split.outputs["Y"],ramp.inputs[0])
link(ramp.outputs[0],nodes.get("Principled BSDF").inputs["Base Color"])
head=joint("Head",root,(0,-.54,.33))
egg("Face",head,(0,0,0),(.94,.85,.91),yellow)
eyes=[]; wings=[]; antennae=[]
for i in [-1,1]:
    eye=joint("Blink",head,(i*.365,-.79,.015))
    eyes.append(eye)
    egg("Eye",eye,(0,0,0),(.133,.085,.184),pupil)
    egg("Catchlight",eye,(-.032,-.079,.061),(.036,.02,.041),white)
    egg("Freckle",eye,(.04,-.077,-.064),(.014,.009,.014),white)
    cheek=egg("Cheek",head,(i*.524,-.676,-.195),(.146,.032,.087),blush)
    cheek.rotation_euler.z=i*.62
    cheek.rotation_euler.x=.25
    ant=joint("Feeler",head,(i*.29,0,.79))
    antennae.append(ant)
    tip=(i*.265,-.105,.52)
    thread("Antenna",ant,[(0,0,0),(i*.08,-.01,.34),tip],.035,espresso)
    egg("Tip",ant,tip,(.098,)*3,espresso)
    egg("Boot",root,(i*.325,.34,-1.015),(.146,.21,.15),espresso)
    wing=joint("Wing pivot",root,(i*.27,.48,.04))
    wings.append(wing)
    for j in [0,1]:
        lobe=joint("Upper" if j==0 else "Lower",wing)
        lobe.rotation_euler.y=i*(.71+j*.67)
        lobe.rotation_euler.x=-.35
        length=1.94-j*.59
        w=.42-.11*j
        egg("Membrane",lobe,(0,0,length*.5),(w,.064,length*.5),glass)
        pts=[(w*sin(a),0,length*(1-cos(a))*.5) for a in [k*pi/12 for k in range(25)]]
        thread("Rim",lobe,pts,.012,vein)
        for u in [-.75,0,.75]:
            thread("Vein",lobe,[(0,0,0),(u*w*.42,-.057,length*.46),(u*w,-.022,length*(.99-.22*abs(u)))],.007,vein)
thread("Smile",head,[(-.17,-.815,-.153),(0,-.817,-.257),(.17,-.815,-.153)],.029,espresso)
arms=joint("Paws",root)
for i in [-1,1]:
    thread("Arm",arms,[(i*.5,-.27,-.34),(i*.62,-.58,-.54),(i*.49,-.88,-.62)],.084,espresso)
    egg("Mitten",arms,(i*.49,-.88,-.62),(.135,.14,.14),espresso)
broom=joint("Sweep",root,(.49,-.88,-.62))
cone("Walnut",broom,(0,0,-.22),.055,.055,1.18,brass)
cone("Brush",broom,(0,0,-.97),.33,.09,.48,straw)
for k in range(16):
    x,y=cos(k*pi/8),sin(k*pi/8)
    thread("Bristle",broom,[(x*.085,y*.085,-.77),(x*.313,y*.313,-1.21)],.02,honey)
cone("Tie",broom,(0,0,-.8),.142,.11,.09,espresso)
jar=joint("Honey pot",root,(0,-1.03,-.75))
cone("Glass",jar,(0,0,0),.445,.425,.64,paint("Crystal",(.96,.98,1),.18,.065),.095)
cone("Honey",jar,(0,0,-.045),.423,.408,.53,honey,.085)
thread("Highlight",jar,[(-.32,-.29,-.17),(-.32,-.29,.09)],.018,white)
cone("Lid",jar,(0,0,.32),.445,.41,.117,brass)
cone("Cloth",jar,(0,0,.242),.49,.37,.10,straw)
egg("Seal",jar,(0,-.43,-.03),(.13,.033,.15),straw)
lens=joint("Magnifier",root,(-.49,-.88,-.62))
cone("Handle",lens,(0,0,.22),.065,.065,.69,espresso)
b.ops.mesh.primitive_torus_add(major_radius=.377,minor_radius=.044)
ring=attach(b.context.object,"Rim",lens,(0,0,.89),brass)
ring.rotation_euler.x=pi/2
egg("Lens",lens,(0,0,.89),(.375,.062,.375),glass)
def point(o,at): o.rotation_euler=(Vector(at)-o.location).to_track_quat('-Z','Y').to_euler()
for loc,power,size,color in [((-4,-5,6),620,4,(1,.88,.69)),((4,-4,2),310,4,(1,.87,.74)),((1,4,5),880,3,(.82,.93,1))]:
    b.ops.object.light_add(type='AREA',location=loc)
    light=b.context.object
    light.data.energy=power
    light.data.shape='DISK'
    light.data.size=size
    light.data.color=color
    point(light,(0,0,0))
b.ops.object.camera_add(location=(0,-10,1.1))
cam=scene.camera=b.context.object
cam.data.type='ORTHO'
cam.data.ortho_scale=4.65
point(cam,(0,0,0))
lens.rotation_euler.y=-.86
scene.frame_start=1
scene.frame_end=64
def key(o,prop): o.keyframe_insert(data_path=prop,frame=n)
for idx,pose in enumerate(['scan','sweep','wait','joy']):
    scene.timeline_markers.new(pose,frame=idx*16+1)
    for f in range(16):
        n=idx*16+f+1
        a=f*pi/8
        sweep=pose=='sweep'
        wait=pose=='wait'
        joy=pose=='joy'
        root.rotation_euler.z=[-.78,.87,.55,-.35][idx]+.052*sin(a)
        root.location.z=.046*sin(a)+(0.12 if sweep else 0)
        key(root,'rotation_euler')
        key(root,'location')
        head.rotation_euler=(.05*cos(a),(-.26 if wait else 0)+.066*sin(a),-.47 if wait else [.21,-.27,0,.1][idx]+.048*cos(a))
        key(head,'rotation_euler')
        for side,wing,ant,eye in zip([-1,1],wings,antennae,eyes):
            wing.rotation_euler.z=side*(.22+(.14 if wait else .55)*sin(a*(2 if wait else 3)))
            wing.rotation_euler.y=side*.12*cos(a*3)
            ant.rotation_euler.y=side*.105*sin(a+.4)
            key(wing,'rotation_euler')
            key(ant,'rotation_euler')
            eye.scale.z=.08 if f==12 else (.57 if f in [11,13] else 1)
            key(eye,'scale')
        broom.rotation_euler=(-.55,-.58+.24*sin(a*2) if sweep else -.16,0)
        key(broom,'rotation_euler')
        for prop,visible in [(broom,wait or sweep),(jar,joy),(lens,idx==0)]:
            prop.scale=(1 if visible else .00001,)*3
            key(prop,'scale')
scene.frame_set(1)
def size(px):
    scene.render.resolution_x=scene.render.resolution_y=px
size(768)
b.ops.wm.save_as_mainfile(filepath=os.path.abspath('scripts/bee/Biz.blend'),compress=True)
def render(n,base,px):
    scene.frame_set(n)
    size(px)
    scene.render.filepath=os.path.abspath(base+'.png')
    b.ops.render.render(write_still=True)
if 'render' in sys.argv:
    for i,pose in enumerate(['scan','sweep','wait','joy']):
        for f in range(16):
            render(16*i+f+1,'Resources/Bee/'+pose+str(f),384 if not i else 192)
else:
    for i in range(4): render(16*i+1,'.build/bee/p'+str(i),384)
