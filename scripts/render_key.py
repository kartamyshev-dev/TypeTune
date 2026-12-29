"""The key of TypeTune as pictures: the panel's switch (KeyOn, KeyOff) and the app icon (AppIcon, AppIconSmall).
Usage: blender -b --python-exit-code 1 -P scripts/render_key.py -- <folder> [samples, 160]; then scripts/make-icon.sh.
Made with Blender 5.0.1, on the processor, about five minutes."""
import bpy, math, sys
args = sys.argv[sys.argv.index("--") + 1:]
OUT, SPP = args[0], int(args[1]) if len(args) > 1 else 160
N=160
def ring(h,n,z,dy=0,hy=None):
    hy=hy or h; r=[]
    for i in range(N):
        t=2*math.pi*i/N; c,s=math.cos(t),math.sin(t)
        r.append((h*math.copysign(abs(c)**(2/n),c),dy+hy*math.copysign(abs(s)**(2/n),s),z))
    return r
def loft(name,rings,cap=True,dish=None):
    v=[p for r in rings for p in r]; f=[]
    for k in range(len(rings)-1):
        for i in range(N):
            j=(i+1)%N; f.append((k*N+i,k*N+j,(k+1)*N+j,(k+1)*N+i))
    if cap: f.append(tuple((len(rings)-1)*N+i for i in range(N)))
    m=bpy.data.meshes.new(name); m.from_pydata(v,[],f); m.update()
    for p in m.polygons: p.use_smooth=True
    o=bpy.data.objects.new(name,m); bpy.context.collection.objects.link(o); return o
def arc(n): return [math.pi/2*i/n for i in range(n+1)]
def tile():
    R=[ring(1.0,5,-.30)]; b=.045
    R+=[ring(1.0-b+b*math.cos(t),5,-b+b*math.sin(t)) for t in arc(8)]
    w=.865; e=.022
    R+=[ring(w+e-e*math.sin(t),5.2,-e+e*math.cos(t)) for t in arc(8)]
    R+=[ring(w,5.2,-.24),ring(w-.03,5.2,-.27)]
    return loft("tile",R)
def dish(x,y,T): 
    u=min(1,max(abs(x),abs(y))/T); return -.05*(1-(x/T)**2)*(1-u**6)
B,T,H,DY,RR=.845,.645,.46,.075,.06
def key(lift=0):
    n0,n1=5.4,4.8; R=[]; h1=T+RR*.62
    for i in range(18):
        u=i/17; h=B+(h1-B)*(u**.80); R.append(ring(h,n0+(n1-n0)*u,-.20+lift+(H-RR)*u,DY*u))
    z=-.20+lift+H-RR
    for t in arc(12)[1:]: R.append(ring(h1-RR*(1-math.cos(t)),n1,z+RR*math.sin(t),DY))
    top=h1-RR
    for i in range(1,33):
        u=1-i/33; q=ring(top*u,n1-(n1-2.4)*(1-u),0,0); R.append([(x,y+DY,z+RR+dish(x,y,top)) for x,y,_ in q])
    return loft("key",R),z+RR,top
def bar(z0,top,lift):
    L,W,y0=(.27,.055,-.36) if SMALL else (.20,.032,-.395); R=[]
    def cap(g,z): 
        r=[]
        for i in range(N):
            t=2*math.pi*i/N; c,q=math.cos(t),math.sin(t); r.append(((L if c>0 else -L)+(W-g)*c,y0+DY+(W-g)*q,z0+dish((L if c>0 else -L)*.6,y0,top)+z))
        return r
    R=[cap(0,-.03),cap(0,.012)]+[cap(.014*(1-math.cos(t)),.012+.014*math.sin(t)) for t in arc(6)[1:]]
    return loft("bar",R)
def mat(name,**k):
    m=bpy.data.materials.new(name); m.use_nodes=True; b=m.node_tree.nodes["Principled BSDF"]
    for q,x in k.items(): b.inputs[q.replace("_"," ")].default_value=x
    return m,b
def hexc(h): 
    v=[int(h[i:i+2],16)/255 for i in(1,3,5)]; return tuple(x/12.92 if x<=.04045 else((x+.055)/1.055)**2.4 for x in v)+(1,)
def grain(m,b,scale,strength,stretch=None):
    n=m.node_tree; t=n.nodes.new("ShaderNodeTexNoise"); t.inputs["Scale"].default_value=scale; t.inputs["Detail"].default_value=3
    g=n.nodes.new("ShaderNodeBump"); g.inputs["Strength"].default_value=strength; g.inputs["Distance"].default_value=.004
    c=n.nodes.new("ShaderNodeTexCoord"); p=n.nodes.new("ShaderNodeMapping"); p.inputs["Scale"].default_value=stretch or (1,1,1)
    n.links.new(c.outputs["Object"],p.inputs["Vector"]); n.links.new(p.outputs["Vector"],t.inputs["Vector"]); n.links.new(t.outputs["Fac"],g.inputs["Height"]); n.links.new(g.outputs["Normal"],b.inputs["Normal"])
def area(loc,size,sy,power,color="#ffffff",at=(0,0,0)):
    l=bpy.data.lights.new("a","AREA"); l.shape="RECTANGLE"; l.size=size; l.size_y=sy; l.energy=power; l.color=hexc(color)[:3]
    o=bpy.data.objects.new("a",l); o.location=loc; bpy.context.collection.objects.link(o)
    import mathutils; o.rotation_euler=(mathutils.Vector(at)-mathutils.Vector(loc)).to_track_quat("-Z","Y").to_euler(); return o
TILE = dict(Base_Color=hexc("#c3c5c8"), Roughness=.28, Metallic=1.0)
KEY = dict(Base_Color=hexc("#26272a"), Roughness=.46)
GLOW = "#ff7a00"
def sky(w):                                   # a soft studio: bright above, dark in front
    n=w.node_tree; bg=n.nodes["Background"]; c=n.nodes.new("ShaderNodeTexCoord"); p=n.nodes.new("ShaderNodeSeparateXYZ"); r=n.nodes.new("ShaderNodeMapRange"); r.interpolation_type="SMOOTHERSTEP"
    r.inputs["From Min"].default_value=-.30; r.inputs["From Max"].default_value=.85; r.inputs["To Min"].default_value=.10; r.inputs["To Max"].default_value=1.9
    n.links.new(c.outputs["Generated"],p.inputs[0]); n.links.new(p.outputs["Y"],r.inputs["Value"]); n.links.new(r.outputs["Result"],bg.inputs[1]); bg.inputs[0].default_value=hexc("#dfe5ee")
SMALL=ICON=False
def scene(on):
    bpy.ops.wm.read_factory_settings(use_empty=True); s=bpy.context.scene
    w=bpy.data.worlds.new("w"); s.world=w; w.use_nodes=True; sky(w)
    t=tile(); m,b=mat("tile",**TILE); grain(m,b,220,.05); t.data.materials.append(m)
    lift=0 if on else -.04; k,z0,top=key(lift); m,b=mat("key",**KEY); 
    grain(m,b,260,.10)
    k.data.materials.append(m)
    h=bar(z0,top,lift)
    m,b=mat("bar",**(dict(Emission_Color=hexc(GLOW),Emission_Strength=1.7,Base_Color=hexc(GLOW)) if on else dict(Base_Color=hexc("#4a4743"),Roughness=.35))); h.data.materials.append(m)
    for o in (area((0,2.6,2.9),3.0,1.4,75),area((-2.9,.3,2.4),.6,2.6,22,"#e8f0ff"),area((0,-2.4,2.6),2.4,.8,10,"#fff2e2")): o.visible_glossy=False
    area((0,-4.2,1.5),3.4,1.0,22,"#dfe6f2")          # a low softbox in front: it draws the skirt
    s.view_settings.exposure=.35
    cam=bpy.data.cameras.new("c"); cam.type="PERSP"; cam.lens=110*(.805/.905 if ICON else 1); o=bpy.data.objects.new("c",cam); o.location=(0,0,6.75); bpy.context.collection.objects.link(o); s.camera=o
    r=s.render; r.engine="CYCLES"; r.resolution_x=r.resolution_y=SIZE; r.film_transparent=True; r.threads_mode="FIXED"; r.threads=5; r.image_settings.file_format="PNG"; r.image_settings.color_mode="RGBA"
    y=s.cycles; y.device="CPU"; y.samples=SPP; y.use_denoising=True; y.denoiser="OPENIMAGEDENOISE"; y.max_bounces=8; y.use_adaptive_sampling=True
    s.view_settings.view_transform="AgX"; s.view_settings.look="AgX - Medium High Contrast"
for name, side, on, small, icon in (("KeyOn", 480, True, False, False), ("KeyOff", 480, False, False, False),
                                    ("AppIcon", 1024, True, False, True), ("AppIconSmall", 512, True, True, True)):
    SMALL, ICON, SIZE = small, icon, side
    scene(on)
    bpy.context.scene.render.filepath = f"{OUT}/{name}.png"
    bpy.ops.render.render(write_still=True)
