#include <metal_stdlib>
using namespace metal;
#define WALLPAPER(name) kernel void name(texture2d<float, access::write> out [[texture(0)]],constant float &t [[buffer(0)]], uint2 id [[thread_position_in_grid]])
#define UV ((float2(id)+.5)/float2(out.get_width(),out.get_height()))
#define EMIT(color) out.write(float4(saturate((color)+(hash(float2(id))-.5)*.006),1),id)
constant float2 asp = float2(1.777778,1);
float hash(float2 p) {
    float3 q = fract(p.xyx * float3(.1031,.1030,.0973));
    q += dot(q,q.yzx+33.33);
    return fract((q.x+q.y)*q.z);
}
float noise(float2 p) {
    float2 f = fract(p), q=floor(p);
    f = f*f*(3.-2.*f);
    return mix(mix(hash(q),hash(q+float2(1,0)),f.x),
               mix(hash(q+float2(0,1)),hash(q+1.),f.x),f.y);
}
float fbm(float2 p) {
    float sum=0., amp=.51;
    for (int i=0;i<6;i++) {
        sum += amp*noise(p);
        p = float2(1.69*p.x+1.15*p.y,-1.15*p.x+1.69*p.y)+float2(21.3,1.9);
        amp *= .50;
    }
    return sum;
}
float ridge(float x) {
    float r=0,amp=.35;
    for(int i=0;i<8;i++){
        r += (1-abs(fract(x)*2-1))*amp;
        x=x*2.081+13.314;
        amp *= .63;
    }
    return r;
}
float starfield(float2 p, float t) {
    float sum=0.;
    for(int i=0;i<3;i++) {
        float2 q = p*(i==0 ? 135. : i==1 ? 61. : 23.);
        float2 k = floor(q);
        float h=hash(k);
        if(h < .83) continue;
        float2 d = fract(q)-.12-.76*float2(hash(k+37),hash(k+81));
        float r=length(d)*float(i==0 ? 8. : i==1 ? 14. : 23.);
        float twinkle = .78+.22*sin(t*(1.+floor(h*4.))+h*45.);
        float mag = (h-.83)*5.88;
        sum += twinkle*mag*mag*(.36+.5*i)*(exp(-r*r*1.9)+.16*exp(-r*.8));
    }
    return sum;
}
float2 ripples(float2 uv, float dy, float t) {
    float z = sqrt(max(dy,0.));
    float2 motion = float2(cos(t),sin(t));
    float2 v = float2(uv.x*56,dy*420)/(z+.6);
    float h = noise(v+.6*motion) + .5*noise(v*2.-motion.yx)+.3*noise(v*.48+motion);
    return float2(.012*(noise(v*.5-motion)-.5),.09*(h-.9))*z;
}
float3 lights(float2 p, float t) {
    float x=p.x+(p.y-.45)*(p.x-.48)*.5;
    float3 color=0;
    for(int i=0;i<3;i++){
        float k=float(i);
        float u=x*7.+.29*sin(t+2.*k)+k*3.4;
        float wave=u+.87*sin(1.93*u+.46*cos(t))+.31*sin(4.6*u+t+2.*k)+.08*sin(u*11.+t);
        float base=.376 + .061*k + .14*cos(wave*.84+.56) + .063*sin(u*.89)
                   +.028*(noise(float2(u*5.,sin(t)*.5))-0.5);
        float h = base-p.y;
        float fine=noise(float2(u*37.,wave+.55*cos(t)))*.56 +noise(float2(u*120.,wave+.8*sin(t)))*.3;
        float intensity=(.24+.93*noise(float2(wave*1.7,u*.4+.55*sin(t))))*(.47+fine);
        float3 tint=mix(float3(.025,1.,.63),float3(.195,.28,1.),smoothstep(.0,.30,h+.10*k));
        tint=mix(tint,float3(.65,.2,.96),.54*smoothstep(.22,.38,h));
        float curtain = smoothstep(-.032,.065,h)*exp(-max(h,0.)*6.)+.14*exp(-abs(h)*10.);
        color += tint*curtain*intensity*(i==0 ? 1.21 : i==1 ? .57 : .32);
    }
    return color;
}
WALLPAPER(aurora) {
    float2 uv=UV,p=uv;
    float dy=p.y-.773;
    if(dy>0) {
        p.y-=dy*2.;
        p+=ripples(p,dy,t);
    }
    float3 c=mix(float3(.012,.036,.13),float3(.08,.38,.53),p.y*p.y*2.);
    c += float3(.02,.085,.20)*fbm(p*float2(6,10));
    c += float3(.35,.25,.48)*exp(-abs(.68-p.y)*13.);
    c += lights(p,t);
    c += float3(.72,.86,1.)*starfield(p*asp,t);
    for(int i=0;i<3;i++) {
        float f=i;
        float side = abs(2.*p.x-.95);
        float x=p.x*(3.7-f*.63)+8.7*f+.7*noise(float2(p.x*6.,8.7*f));
        float contour = .715+.071*f-.212*side-.224*(ridge(x)-.31);
        if (p.y>contour) {
            float d=p.y-contour;
            float2 q=p*float2(1.778,1);
            float valley = fbm(q*float2(27,10));
            float slope=fbm(float2(170.*q.x-67.*q.y+valley*9.,q.y*20));
            float snow=smoothstep(.44,.67,slope+valley*.7-1.6*d-.22*f-.24*smoothstep(.64,.76,p.y));
            float3 base = mix(float3(.095,.185,.305),float3(.012,.043,.095),.5*f);
            c=base*(.64+.70*valley);
            c+=float3(.41,.6,.81)*snow*exp(-d*11.)*(.19+.83*valley);
            c+=float3(.036,.103,.154)*smoothstep(.65,.77,p.y);
        }
    }
    float near = .816-.117*abs(p.x*2.-1.)-.048*ridge(p.x*6.4+1.6)+.012*noise(float2(p.x*475.,9.1));
    if(p.y>near) c=float3(.009,.025,.054)+float3(.012,.036,.061)*smoothstep(.719,.78,p.y);
    if(dy>0) {
        c*=float3(.56,.74,.92)*(1.-1.8*dy);
        c+=.06*noise(float2(uv.x*18.,uv.y*840.)) * float3(.13,.5,.75);
    }
    c*=1.08-.69*dot(uv-.5,uv-.5);
    EMIT(c);
}

WALLPAPER(dusk) {
    float2 uv=UV,p=uv;
    float dy=p.y-.777;
    if(dy>0) {
        p.y-=dy*2;
        p+=ripples(uv,dy,t);
    }
    float2 v=(p-float2(.635,.414))*asp;
    float r=length(v);
    float3 c=mix(float3(.225,.135,.323),float3(.988,.429,.355),smoothstep(-.16,.47,p.y));
    c=mix(c,float3(1.,.735,.41),smoothstep(.29,.64,p.y));
    c+=float3(.42,.30,.087)*exp(-3.9*r);
    float2 wind=.12*float2(cos(t),sin(t));
    float clouds=fbm(p*float2(4,27)+wind);
    float cloud=smoothstep(.52,.72,clouds+.22*(fbm(p*float2(12.,73.)+wind.yx)-.5));
    c=mix(c,float3(.53,.19,.32)+.49*p.y,cloud*.55);
    c+=float3(.4,.225,.1)*exp(-abs(clouds-.54)*60.)*smoothstep(.0,.55,p.y);
    c+=float3(.31,.30,.13)*exp(-abs(r-.087)*18.);
    c=mix(c,float3(1.,.979,.777),1.-smoothstep(.091,.0925,r));
    for(int i=0;i<8;i++) {
        float k=float(i);
        float x=p.x*(4.4-.3*k)+k*24.4;
        float top=.549+.043*k-.052*cos(x*3.+k)-.13*abs(p.x-.60)-.092*ridge(x*2.1);
        float d=p.y-top;
        if(d>0) {
            float depth=k/7.;
            float3 distant=float3(.83,.345,.35)+float3(.32,.23,.08)*exp(-r*4.3);
            c=mix(distant,float3(.082,.045,.155),pow(depth,.86));
            float mist=fbm(float2(p.x*11.+k,p.y*53.)+.23*wind);
            c += float3(1.,.50,.24)*smoothstep(.0,.095,d)*(.14+.24*mist)*(1.-.88*depth);
            c += float3(.32,.12,.038)*exp(-7.*abs(p.x-.635))*(1.-depth);
        }
    }
    if(dy>0) {
        c = c*float3(.91,.70,.81)+float3(.038,.023,.042);
        float spec=exp(-abs(v.x)*21.)*noise(float2(p.x*39.,p.y*420.));
        c+=float3(1.,.62,.29)*spec*1.35;
    }
    c*=1.02-.47*dot(uv-.5,uv-.5);
    EMIT(c);
}

WALLPAPER(tide) {
    float2 uv=UV;
    float x=uv.x,y=uv.y;
    float3 c=mix(float3(.018,.018,.104),float3(.086,.065,.285),1-y);
    c+=float3(.043,.16,.28)*exp(-6.*length(uv-float2(.17,.3)));
    c+=float3(.16,.035,.28)*exp(-4.*length(uv-float2(.78,.32)));
    for(int i=0;i<7;i++) {
        float k=float(i);
        float u=x*5.4+.88*k+.24*cos(t+k*.8);
        float v=u+.77*sin(1.3*u+.36*sin(t+.7*k))+.42*cos(.63*u);
        float y0=.302+.081*k+.17*cos(.85*v+.52*sin(t))+.11*sin(x*5.6+1.3+.28*cos(t+k));
        float w=.095+.062*sin(1.17*u+.48*sin(t));
        float d=(y-y0)/w;
        float3 blue=mix(float3(.028,.22,.91),float3(.096,.86,1.),.5+.5*cos(.7*u+.34*sin(t)));
        float3 purple=mix(float3(.205,.083,.92),float3(.904,.613,1.),.5+.5*sin(u+1.2));
        float warmth=.5+.5*sin(.52*u-.64*k);
        float3 tint=mix(blue,purple,warmth);
        float focus=.62+.38*cos(1.05*u-.45*cos(t));
        float edge=exp(-abs(d)*17.);
        float hot=exp(-abs(d)*87.);
        float wash=exp(-abs(d)*1.62);
        float lines=pow(.5+.5*cos(99.*d+u+sin(7.*d+u+t)*2.1),9.);
        float backlight=pow(.5+.5*cos(v-.5*sin(t)),3.);
        float blend = smoothstep(-.05,.10,d)*(1.-smoothstep(.25,4.,d));
        c=mix(c,float3(.016,.022,.154)+.029*tint,blend*.78);
        c+=tint*wash*(.39+.31*backlight+.22*lines)*focus;
        c+=tint*edge*focus*.63;
        c+=(.42+.59*tint)*hot*focus*.82;
        c+=tint*.34*exp(-abs(d-.35)*21.)*backlight;
        c+=tint*.11*exp(-abs(d-.62)*15.)*focus;
    }
    c*=1.23-.91*dot(uv-.5,uv-.5);
    EMIT(c);
}

float2 rot(float2 p, float a) { return float2(p.x*cos(a)-p.y*sin(a),p.x*sin(a)+p.y*cos(a)); }
WALLPAPER(orbit) {
    float2 uv=UV;
    float2 p=rot((uv-float2(.56,.50))*asp,.289);
    float r=length(p);
    float R=.31;
    float3 amber=float3(1.,.51,.19), fire=float3(1.,.251,.048);
    float3 c=float3(.031,.024,.069);
    float2 q=p*float2(2.4,8.5);
    float dust=fbm(q+fbm(q*1.1)*1.81);
    float nebula=exp(-abs(p.y+.06-.11*p.x)*4.97)*dust*dust;
    c+=float3(.58,.199,.109)*nebula;
    c+=float3(.075,.073,.170)*dust*exp(-r*1.9);
    c+=float3(1.,.81,.61)*starfield(p,t);
    float f=.5+.5*dot(normalize(p),float2(-.8,-.6));
    c+=fire*exp(-abs(r-R)*16.)*f*f*.72;
    c+=amber*exp(-abs(r-R)*134.)*f*.73;
    float2 halo=p+float2(.267,.159);
    c+=amber*exp(-length(halo)*7.)*(.54+.06*sin(t));
    if(r<R) {
        float3 N=float3(p/R,sqrt(1.-r*r/(R*R)));
        float lon=atan2(N.x,N.z);
        float lat=asin(N.y);
        float2 flow=float2(lon+.07*sin(t),6.*lat+.021*cos(t));
        float storm=fbm(flow*3.1+float2(.09*sin(t),.13*cos(t)));
        float band=fbm(flow*1.7+storm*.49+fbm(flow)*.78);
        float streak=fbm(flow*float2(11.,20.)+storm*2.7);
        float cloud = .84*band+.57*storm+.31*streak;
        float3 albedo=mix(float3(.46,.104,.04),float3(1.,.674,.288),smoothstep(.42,.91,cloud));
        albedo=mix(albedo,float3(1.,.893,.61),smoothstep(.9,1.26,cloud));
        float light=dot(N,normalize(float3(-.84,-.58,-.38)));
        float night=smoothstep(-.36,.41,light);
        float3 base=float3(.032,.015,.045)+float3(.032,.015,.027)*cloud;
        c=base+albedo*night*1.38;
        c+=fire*pow(1.-N.z,2.)*f*1.43;
        c+=amber*pow(1.-N.z,5.5)*f;
        c+=float3(.059,.068,.14)*pow(1.-N.z,3.)*(1.-f);
        float shadow=N.y-N.z*.19;
        c*=1.-.41*smoothstep(.15,.16,shadow)*(1.-smoothstep(.29,.335,shadow));
    }
    float2 ring=float2(p.x,p.y/.18);
    float distance=length(ring);
    if((p.y>0 || r>R) && distance>.351 && distance<.846) {
        float grain=noise(float2(distance*270.,16.8));
        float ringLight=.68+.28*cos(atan2(ring.y,ring.x)*3.-t);
        float mask=smoothstep(.365,.484,distance)*(1.-smoothstep(.65,.801,distance));
        mask*=1.-.97*smoothstep(.583,.587,distance)*(1.-smoothstep(.601,.604,distance));
        float particles=noise(float2(distance*1600.,6.1));
        float thickness=grain*.72+.24*particles+.18*cos(distance*101.);
        float glow = .39+.22*ringLight+.53*exp(-abs(distance-.585)*24.);
        float3 rings=(amber+.37*fire+.22*grain)*glow*(.42+.85*thickness);
        float shade=1.-.78*smoothstep(.13,.21,p.x)*(1.-smoothstep(-.021,.067,p.y));
        c=mix(c,rings*shade,saturate(mask*(.67+.34*thickness)));
        c+=amber*glow*(exp(-abs(distance-.612)*840.)*.8+.36*exp(-abs(distance-.748)*820.));
    }
    c+=float3(1.,.88,.63)*exp(-length(halo)*113.)*(1.9+.3*cos(t));
    c+=amber*exp(-abs(halo.y-.28*halo.x)*291.-abs(halo.x)*5.5)*(.31+.055*sin(t));
    c*=1.07-.66*dot(uv-.5,uv-.5);
    EMIT(c);
}
