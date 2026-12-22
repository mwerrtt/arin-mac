import bpy as b,math as m,mathutils as mu,os
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene
s.render.engine='CYCLES'
s.cycles.samples=18
s.cycles.use_denoising=True
s.cycles.max_bounces=12
s.cycles.transmission_bounces=10
s.render.resolution_x=s.render.resolution_y=320
s.render.resolution_percentage=100
s.render.film_transparent=True
w=b.data.worlds.new('studio')
w.color=(.11,.10,.09)
s.world=w
def mat(name,col,t,rough,metal=0):
 a=b.data.materials.new(name);a.use_nodes=True
 n=a.node_tree.nodes.get('Principled BSDF')
 for k,v in [('Base Color',(*col,1)),('Roughness',rough),('Transmission Weight',t),('Metallic',metal),('IOR',1.46)]:n.inputs[k].default_value=v
 return a
glass=mat('Glass',(.93,.98,1),1,.075)
honey=mat('Honey',(1,.35,.009),.54,.14)
gold=mat('Gold',(1,.57,.11),0,.24,.78)
def lathe(name,pts,material,z=0,x=0):
 n=96
 verts=[(x+r*m.cos(2*m.pi*i/n),r*m.sin(2*m.pi*i/n),h+z) for r,h in pts for i in range(n)]
 faces=[(j*n+i,j*n+(i+1)%n,(j+1)*n+(i+1)%n,(j+1)*n+i) for j in range(len(pts)-1) for i in range(n)]
 mesh=b.data.meshes.new(name);mesh.from_pydata(verts,[],faces)
 obj=b.data.objects.new(name,mesh);s.collection.objects.link(obj)
 obj.data.materials.append(material)
 for f in mesh.polygons:f.use_smooth=True
 sub=obj.modifiers.new('soft','SUBSURF');sub.levels=2
lathe('Jar',[(0,0),(.78,0),(.94,.025),(1,.12),(1.04,.35),(1.04,1.26),(1,1.45),(.78,1.61),(.76,1.72),(.86,1.74),(.86,1.85),(.76,1.88),(.69,1.85),(.69,1.61),(.94,1.42),(.96,1.19),(.96,.3),(.89,.14),(0,.14)],glass)
lathe('Honey',[(0,.15),(.86,.15),(.946,.23),(.946,1.19),(.94,1.25),(.91,1.16),(.74,1.15),(.52,1.17),(.34,1.14),(.21,1.2),(.1,1.23),(0,1.32)],honey)
for z in [1.64,1.7]:lathe('Band',[(.75,z),(.81,z),(.81,z+.046),(.75,z+.046)],gold)
def point(o):o.rotation_euler=(mu.Vector((0,0,1.2))-o.location).to_track_quat('-Z','Y').to_euler()
for loc,power,width,height,col in [((-3,-4,4),340,1.2,5,(1,.95,.86)),((4,-2,3),400,.7,5,(.74,.87,1)),((1,3,3),650,3,3,(1,.65,.25)),((-4,1,1),260,.4,4,(1,.82,.4))]:
 b.ops.object.light_add(type='AREA',location=loc);a=b.context.object;point(a);a.data.energy=power;a.data.shape='RECTANGLE';a.data.size=width;a.data.size_y=height;a.data.color=col
b.ops.object.camera_add(location=(0,-8,3.45));s.camera=b.context.object;point(s.camera);s.camera.data.type='ORTHO';s.camera.data.ortho_scale=3.24;s.camera.location.z+=.09
# Generate pre-rendered fill levels for the two macOS builds.
liquid=b.data.objects['Honey']
for i in range(13):
 liquid.hide_render=i==0
 liquid.scale.z=0.12+i*0.09
 liquid.location.z=.15*(1-liquid.scale.z)
 s.render.filepath=os.path.abspath('Resources/Honey/level%d.png'%i)
 b.ops.render.render(write_still=True)
