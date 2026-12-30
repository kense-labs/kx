// Linear HDR forward rendering for a wet horizontal receiver at world y=0.
// Coordinates are metres, +Z forward. Projection is shared by both views.
namespace shaders_wet;

// Six 90 degree views per light. The last row holds six orthographic
// overhead tiles covering 72 metres along the receiver. Both passes use
// the same face coordinate convention, including the screen Y inversion.
let SHADOW_VS = """
    layout(set=0,binding=0,std430) readonly buffer Mesh { vec4 stream[]; };
    layout(set=0,binding=1,std430) readonly buffer Sources { vec4 sources[]; };
    layout(set=1,binding=0) uniform Tile { vec4 tile; };
    layout(location=0) out vec3 delta;
    void main(){
        vec3 p=stream[gl_VertexIndex*3].xyz;
        int f=int(tile.x);
        if(tile.y==tile.z){
            delta=vec3(0.,max(.01,48.-p.y),0.);
            gl_Position=vec4(p.x/6.,(p.z-6.-tile.x*12.)/6.,delta.y/49.,1.);
        }else{
            delta=p-sources[int(tile.y)*2].xyz;
            vec3 q=f<2 ? delta.zyx : f<4 ? delta.xzy : delta;
            float z=q.z*(f%2==0?1.:-1.);
            gl_Position=vec4(q.xy,(z-.025)*1.00061,z);
        }
    }
""";

let SHADOW_FS = """
    layout(location=0) in vec3 delta;
    layout(location=0) out float radial;
    void main(){ radial=length(delta); }
""";

let VIEW = """
    vec4 projectPoint(vec3 p, vec3 eye, vec4 lens, float flip) {
        vec3 q = p - eye;
        return vec4(q.x * lens.x * lens.y + lens.z*q.z, q.y * lens.y * flip + lens.w*q.z,
                    (q.z - 0.06) * (120.0/119.94), q.z);
    }
""";

let WORLD_VS = """
    layout(set=1,binding=0) uniform View { vec4 camera; vec4 previous; vec4 lens; vec4 weather; };
    layout(location=0) in vec3 position;
    layout(location=1) in vec3 normal;
    layout(location=2) in vec4 tint;
    layout(location=3) in vec2 uv;
    layout(location=0) out vec3 P;
    layout(location=1) out vec3 N;
    layout(location=2) out vec4 paint;
    layout(location=3) out vec2 tex;
    void main() {
        P=position; N=normal; paint=tint; tex=uv;
        gl_Position=projectPoint(P,camera.xyz,lens,weather.y);
    }
""";

let WORLD_FS = """
    layout(set=3,binding=0) uniform View { vec4 camera; vec4 previous; vec4 lens; vec4 weather; };
    layout(set=2,binding=0) uniform sampler2D detail;
    layout(set=2,binding=1) uniform sampler2D glyph;
    layout(set=2,binding=2) uniform sampler2D planar;
    layout(set=2,binding=3) uniform sampler2D shadows;
    layout(set=2,binding=4,std430) readonly buffer Lights { vec4 lights[]; };
    layout(location=0) in vec3 P;
    layout(location=1) in vec3 N;
    layout(location=2) in vec4 paint;
    layout(location=3) in vec2 tex;
    layout(location=0) out vec4 surface;
    const float PI=3.14159265;
    float sat(float x){return clamp(x,0.,1.);}
    float noise(vec2 p){return textureLod(detail,p/256.,0.).r;}
    vec2 shadowUV(vec2 xy,vec2 cell){
        return (cell+clamp(vec2(.5)+vec2(.5,-.5)*xy,vec2(.002),vec2(.998)))/
               vec2(6.,weather.w+1.);
    }
    float visibility(int id,vec3 p,float distanceToLight,float nl){
        vec3 a=abs(p);
        bool x=a.x>=max(a.y,a.z);
        vec3 q=x ? p.zyx : a.y>=a.z ? p.xzy : p;
        float face=(x?0.:a.y>=a.z?2.:4.)+(q.z<0.?1.:0.);
        vec2 st=q.xy/max(abs(q.z),.001);
        vec2 cell=vec2(face,float(id));
        float limit=distanceToLight-(.013+distanceToLight*(.004+.015*(1.-nl)));
        float sum=0.;
        for(int j=0;j<4;j++){
            vec2 shift=(vec2(j&1,j>>1)-.5)*.006;
            float hit=textureLod(shadows,shadowUV(st+shift,cell),0.).r;
            sum+=step(limit,hit);
        }
        return .085+.915*sum*.25;
    }
    vec2 drops(vec2 p, float time){
        vec2 point=floor(p);
        vec3 h=textureLod(detail,(point+.5)/256.,0.).rgb;
        vec2 d=fract(p)-.5-(h.xy-.5)*.24;
        float age=fract(time*1.35+h.z);
        float r=length(d);
        float x=r-age*.38;
        return d/max(.001,r)*sin(x*135.)*exp(-abs(x)*43.)*(1.-age)*smoothstep(0.,.12,age);
    }
    vec3 brdf(vec3 albedo, float rough, float metal, vec3 n, vec3 v, vec3 l) {
        float nl=sat(dot(n,l)); float nv=max(.02,dot(n,v));
        vec3 h=normalize(v+l);
        float nh=sat(dot(n,h)); float vh=sat(dot(v,h));
        float a=max(.014,rough*rough); float a2=a*a;
        float t=nh*nh*(a2-1.)+1.;
        float D=a2/(PI*t*t);
        float k=(rough+1.)*(rough+1.)*.125;
        float G=.25/(mix(nl,1.,k)*mix(nv,1.,k));
        vec3 f0=mix(vec3(.035),albedo,metal);
        vec3 F=f0+(1.-f0)*pow(1.-vh,5.);
        return ((1.-metal)*albedo*(1.-F)/PI+D*G*F)*nl;
    }
    void main() {
        vec3 n=normalize(N); vec3 v=normalize(camera.xyz-P);
        float depth=P.z-camera.z;
        int kind=int(paint.w+.5);
        vec3 base=paint.rgb;
        float metal=0.; float rough=.64; float wet=0.; float ao=1.;
        vec2 plane=abs(n.y)>.68 ? P.xz : vec2(abs(n.z)>.65?P.x:P.z,P.y);
        vec4 grit=texture(detail,plane*vec2(.55,.53))-.5;
        float low=noise(plane*1.7);
        float blot=noise(plane*14.);
        float stain=noise(vec2(plane.x*26.,plane.y*.7));
        vec3 emission=vec3(0);
        // 1 pavement, 2 wood, 3 painted metal, 4 emissive, 5 backlit print,
        // 6 glazing, 7 masonry, 8 leaf, 9 sky, 10 tiled wall, 11 ribbed paper,
        // 12 printed lantern, 13 cutout ink, 14 translucent privacy screen.
        if (kind==9) {
            surface=vec4(base*(.85+.22*low),depth); return;
        }
        if (kind==1) {
            vec2 tile=plane*vec2(1.75,2.72);
            tile.x+=.5*mod(floor(tile.y),2.);
            vec2 st=fract(tile);
            vec2 rim=min(st,1.-st)*vec2(.571,.368);
            float edge=min(rim.x,rim.y);
            float joint=1.-smoothstep(.001,.006+fwidth(edge)*.65,edge+grit.r*.004);
            float stone=noise(floor(tile)*19.21);
            float pool=noise(plane*1.24)*.55+noise(plane*3.4)*.26+blot*.12+grit.y*.048;
            wet=weather.x*smoothstep(.305,.528,pool);
            float damp=weather.x*(.52+.48*wet);
            base*= (.45+stone*.55+low*.18+grit.r*.64+blot*.24)*(1.-.55*damp)*(1.-.72*joint);
            vec2 slope=(grit.gb*.23+(textureLod(detail,plane*vec2(.09,.15),0.).gb-.5)*.105);
            slope+=sign(st-.5)*vec2(rim.x<rim.y?1.:0.,rim.y<=rim.x?1.:0.)*
                     (.43*smoothstep(0.,.005,edge)*(1.-smoothstep(.005,.011,edge)));
            slope*=mix(.68,.038,wet);
            slope+=(textureLod(detail,plane*.029,0.).gb-.5)*.013;
            slope+=weather.x*(.127*drops(plane*2.25,camera.w)+.083*drops(plane*3.4+32.,camera.w*.85));
            n=normalize(vec3(slope.x,1.,slope.y));
            rough=mix(.72,.12,damp)+joint*.16;
            ao=1.-.5*joint;
        } else if (kind==13) {
            float alpha=texture(glyph,tex).r;
            base=mix(vec3(.018,.034,.057),vec3(.01),alpha);
            emission=paint.rgb*alpha;
        } else if (kind==14) {
            float shade=smoothstep(.86,1.97,P.y);
            float grain=noise(plane*vec2(65.,2.3));
            emission=base*(.23+.82*shade)*(.61+.38*grain+.42*low)*(.89+.21*blot+.12*grit.y);
            base=vec3(.008);
        } else if (kind==4 || kind==5 || kind==11 || kind==12) {
            float mask=(kind==5 || kind==12) ? texture(glyph,tex).r : 0.;
            float rib=(kind==11 || kind==12) ? .65+.35*smoothstep(.06,.31,abs(fract(P.y*61.)-.5)) : 1.;
            emission=base*mix(1.,.002,mask)*rib*(.85+.17*blot+.16*grit.y);
            base=vec3(.006);
        } else {
            if (kind==2) {
                float grain=noise(vec2(plane.x*165.+low*3.,plane.y*3.2));
                base*=.28+grain*.69+stain*.44+grit.x*.24;
                rough=.41;
            } else if (kind==3) {
                metal=.63; rough=.29+blot*.15;
            } else if (kind==6) {
                rough=.14; metal=.62;
                emission=base*(.44+.4*stain);
            } else if (kind==7 || kind==10) {
                vec2 wall=plane*(kind==7?vec2(3.2,9.7):vec2(7.5,7.5));
                if(kind==7) wall.x+=.5*mod(floor(wall.y),2.);
                vec2 d=abs(fract(wall)-.5);
                float seam=smoothstep(.45,.495,max(d.x,d.y));
                base*=(1.-seam*.38)*(.57+.65*noise(floor(wall)*3.27));
                rough=kind==7?.72:.29;
            } else if(kind==8) {
                float veins=sin(tex.y*51.+tex.x*31.)*.07+.93;
                base*=veins*(.48+.65*tex.x);
                emission=base*.052; rough=.33;
            }
            float runoff=noise(plane*vec2(73.,2.1)+low);
            base*=.24+.32*blot+.31*low+.43*stain+.31*runoff+.42*grit.x;
            float erosion=exp(-max(0.,P.y)*2.)*(.25+.75*stain);
            base*=1.-erosion*.7;
            ao=.44+.56*smoothstep(0.,.52,P.y);
            n=normalize(n+grit.xyz*(kind==3?.036:kind==6?.012:.135));
        }
        float tileID=clamp(floor(P.z/12.),0.,5.);
        vec2 overhead=shadowUV(vec2(P.x,P.z-tileID*12.-6.)/6.,vec2(tileID,weather.w));
        float cover=48.-textureLod(shadows,overhead,0.).r-P.y;
        float skylight=1.-.78*smoothstep(.03,.46,cover);
        vec3 ambient=vec3(.126,.242,.436)*(.16+.84*sat(n.y*.6+.48))*skylight;
        vec3 radiance=base*ambient*ao;
        vec3 inscatter=vec3(0.);
        float dist=length(P-camera.xyz);
        for(int i=0;i<int(weather.w);++i){
            vec4 source=lights[2*i];
            vec4 power=lights[2*i+1];
            vec3 delta=source.xyz-P;
            float d2=dot(delta,delta);
            // Analytic local haze around finite emitters. Limit the
            // integration to the segment between camera and surface.
            vec3 nearest=delta-v*clamp(dot(delta,v),0.,dist);
            float q2=dot(nearest,nearest);
            float haze=sat(1.-q2*.32);
            inscatter+=power.rgb*haze*haze/(q2+.28);
            float fade=sat(1.-d2/(source.w*source.w));
            if(fade>0. && dot(n,delta)>0.){
                vec3 l=delta*inversesqrt(max(d2,1.e-6));
                vec3 light=power.rgb*fade*fade/(d2+power.w);
                // Broaden highlights for finite emitters.
                float shadow=visibility(i,-delta,sqrt(d2),dot(n,l));
                radiance+=light*brdf(base,max(rough,min(.46,sqrt(power.w/(d2+power.w)))),metal,n,v,l)*ao*shadow;
            }
        }
        if (kind==1 && weather.x>0.) {
            vec4 clip=projectPoint(P,camera.xyz,lens,1.);
            vec2 uv=clip.xy/clip.w*vec2(.5,-.5)+.5;
            float ndv=sat(dot(n,v));
            vec2 bend=n.xz*vec2(.15,.43)*min(1.,3.8/depth);
            vec2 loc=clamp(uv+bend,vec2(.002),vec2(.998));
            float blur=clamp(rough*5.2+log2(max(1.,float(textureSize(planar,0).x)/720.)),0.,4.);
            vec3 reflected=textureLod(planar,loc,blur).rgb;
            vec2 span=vec2(0.,rough*.034);
            reflected=.5*reflected+.25*(textureLod(planar,loc+span,blur).rgb+
                                         textureLod(planar,loc-span,blur).rgb);
            float fresnel=.042+.958*pow(1.-ndv,4.);
            float strength=weather.x*(.48+wet*.52)*ao;
            radiance=mix(radiance,reflected,min(.97,(fresnel+.23)*strength));
        }
        float trans=exp(-pow(dist*.039,1.49));
        vec3 haze=vec3(.064,.152,.246);
        surface=vec4(mix(haze,radiance+emission,trans)+inscatter*.0056,depth);
    }
""";

let FULL_VS = """
    layout(location=0) out vec2 uv;
    void main(){
        uv=vec2((gl_VertexIndex<<1)&2,gl_VertexIndex&2);
        gl_Position=vec4(uv*vec2(2.,-2.)+vec2(-1.,1.),0.,1.);
    }
""";

let GLOW_FS = """
    layout(set=2,binding=0) uniform sampler2D scene;
    layout(location=0) in vec2 uv;
    layout(location=0) out vec4 glow;
    void main(){
        vec2 stepUV=1./vec2(textureSize(scene,0));
        vec3 x=(texture(scene,uv+stepUV).rgb+texture(scene,uv-stepUV).rgb+
                texture(scene,uv+stepUV*vec2(1.,-1.)).rgb+texture(scene,uv+stepUV*vec2(-1.,1.)).rgb)*.25;
        glow=vec4(max(x-.65,vec3(0.)),1.);
    }
""";

let POST_FS = """
    layout(set=3,binding=0) uniform View { vec4 camera; vec4 previous; vec4 lens; vec4 weather; };
    layout(set=2,binding=0) uniform sampler2D scene;
    layout(set=2,binding=1) uniform sampler2D glow;
    layout(set=2,binding=2) uniform sampler2D detail;
    layout(location=0) in vec2 uv;
    layout(location=0) out vec4 pixel;
    vec3 film(vec3 x){
        return clamp((x*(2.51*x+.03))/(x*(2.43*x+.59)+.14),0.,1.);
    }
    // Rain on world-space depth slices. Opaque geometry occludes the streaks.
    float rain(vec2 ray,float d,float depth,float t){
        if(depth<d) return 0.;
        vec2 p=camera.xy+ray*d;
        p.y+=t*7.6;
        p.x+=.094*p.y-t*.76;
        vec2 cell=p*vec2(11.,.69)+d*6.71;
        vec4 r=textureLod(detail,(floor(cell)+.5)/256.,0.);
        vec2 rel=abs(fract(cell)-.5-(r.xy-.5)*vec2(.90,.84));
        float w=.022+d*.004;
        return (1.-smoothstep(0.,w,rel.x))*(1.-smoothstep(.0,.024+r.z*.041,rel.y))*step(.36,r.w);
    }
    void main(){
        vec4 hdr=texture(scene,uv);
        float depth=hdr.a;
        vec2 ray=((uv-.5)*vec2(2.,-2.)-lens.zw)/vec2(lens.x*lens.y,lens.y);
        vec3 bloom=vec3(0);
        for(int i=1;i<=5;i++){
            bloom+=textureLod(glow,uv,float(i)).rgb;
        }
        // Depth-scaled contact darkening, restricted to short separations.
        float occ=0.;
        vec2 radius=vec2(lens.x,1.)*min(.033,.115/max(depth,.05));
        vec2 dir=vec2(.15,.31);
        for(int i=0;i<9;++i){
            float dz=depth-textureLod(scene,uv+dir*radius,0.).a;
            occ+=smoothstep(.008,.08,dz)*(1.-smoothstep(.1,.66,dz));
            dir=mat2(-.791,.725,-.725,-.791)*dir;
        }
        // Reduce subpixel shimmer on wires and bright trim. Filter along
        // the local luminance edge, before applying the display transform.
        vec2 pixelSize=1./vec2(textureSize(scene,0));
        vec3 w=vec3(.2126,.7152,.0722);
        vec2 gradients=vec2(dFdx(dot(hdr.rgb,w)),dFdy(dot(hdr.rgb,w)));
        float contrast=length(gradients);
        vec2 tangent=pixelSize*vec2(-gradients.y,gradients.x)/max(.001,contrast);
        vec3 smoothColor=(textureLod(scene,uv+tangent*.54,0.).rgb+
                          textureLod(scene,uv-tangent*.54,0.).rgb)*.5;
        vec3 c=mix(hdr.rgb,smoothColor,.63*smoothstep(.032,.19,contrast))*(1.-occ*.064)+bloom*.046;
        float mist=rain(ray,1.5,depth,camera.w)+rain(ray,3.8,depth,camera.w)+
                   rain(ray,7.3,depth,camera.w)+rain(ray,11.,depth,camera.w);
        c+=weather.x*mist*(vec3(.142,.171,.23)+.092*bloom);
        vec2 q=uv-.5;
        c*=weather.z*(1.-1.05*dot(q,q));
        c=max(vec3(.0009,.0015,.002),c-vec3(.004,.003,.001));
        c=pow(film(c),vec3(.454545));
        c+=(textureLod(detail,gl_FragCoord.xy/256.,0.).rgb-.5)*.016;
        pixel=vec4(c,1.);
    }
""";

// Red stores optical-axis depth in metres. GB is motion in normalized UV
// (current minus previous). The static world uses translation-only cameras.
let AUX_FS = """
    layout(set=3,binding=0) uniform View { vec4 camera; vec4 previous; vec4 lens; vec4 weather; };
    layout(set=2,binding=0) uniform sampler2D scene;
    layout(location=0) in vec2 uv;
    layout(location=0) out vec4 dataOut;
    void main(){
        float z=texture(scene,uv).a;
        vec2 ray=((uv-.5)*vec2(2.,-2.)-lens.zw)/vec2(lens.x*lens.y,lens.y);
        vec3 p=camera.xyz+vec3(ray,1.)*z;
        vec4 prev=projectPoint(p,previous.xyz,lens,1.);
        vec2 oldUV=prev.xy/max(prev.w,.06)*vec2(.5,-.5)+.5;
        dataOut=vec4(z,uv-oldUV,1.);
    }
""";
