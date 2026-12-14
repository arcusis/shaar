// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include <metal_stdlib>
using namespace metal;
using Plate = texture2d<float>;
constexpr sampler linearSample(filter::linear, address::clamp_to_edge);
constant float3 paper(.976,.976,.953);
constant float3 forest(.008,.404,.282);
constant float3 ink(.035,.141,.106);

float hash(float2 p) {
    float3 q = fract(p.xyx * .1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float noise(float2 p) {
    float2 f = fract(p), i = floor(p);
    f = f*f*(3.-2.*f);
    return mix(mix(hash(i),hash(i+float2(1,0)),f.x),
               mix(hash(i+float2(0,1)),hash(i+1.),f.x),f.y);
}

// Projection in units of frame height. The meadow bends down into the
// foreground from the sill, while the upright gateway stays on its own plane.
float3 valley(float2 p, float t, Plate land, float pan=1.) {
    float u = saturate(t/9.);
    float depth = max(.001,1.-1.12*u);
    float yaw = -.19*pan*depth*sin(4.*u+.8);
    float2 ray = p + float2(yaw,.075*depth);
    float rise = smoothstep(0.,.78,u);
    float2 sun = ray - float2(.034*depth,.094-.155*rise);
    float d = length(sun);
    float glow = exp(-4.2*d);
    float3 sky = mix(float3(.19,.46,.56),float3(.76,.89,.89),rise);
    float3 c = mix(sky,float3(1.,.824,.59),smoothstep(-.57,.09,ray.y));
    c += float3(.33,.16,.04)*glow;
    float haze = noise(ray*float2(5,30)+u*.45)+.4*noise(ray*float2(20,95));
    c += .096*smoothstep(.68,1.28,haze);
    c = mix(c,float3(1.,.995,.82),1.-smoothstep(.061,.063,d));
    for(int k=0;k<7;k++) {
        float z = float(k);
        float x = ray.x*(4.+z*.21)+u*(.04+z*.06)+z*14.;
        float y = .054+z*.038+.065*sin(x*1.4)+.036*sin(x*3.1)+.018*noise(float2(x*6,z));
        y += .004*noise(float2(x*120,z));
        float3 hill = mix(float3(.61,.75,.68),float3(.023,.225,.145),z/6.);
        hill += float3(.23,.23,.045)*exp(-14.*abs(ray.y-y))*(.5+.5*cos(x*2.));
        hill = mix(hill,float3(1.,.87,.63),.48*exp(-z*.28)+glow*.32);
        c = mix(c,hill,smoothstep(y-.002,y+.002,ray.y));
    }
    float zoom = 1.22/depth;
    float2 local = ray/zoom;
    float near = max(0.,local.y-.142);
    local.x = min(local.x,.25)+.238*tanh(max(0.,local.x-.25)/.238);
    local.x *= 1.-min(.28,near*.62);
    local.y -= near*near*.38;
    float2 uv = float2(.723,.503)+local*float2(.5625,1.);
    uv.x = abs(uv.x);
    float4 art = land.sample(linearSample,uv);
    float light = smoothstep(-.05,.6,u);
    float3 grass = art.rgb*mix(float3(.32,.46,.50),float3(1.04,1.,.87),light);
    grass += float3(.21,.104,.022)*exp(-abs(local.y-.135)*18.);
    c = mix(c,grass,art.a);
    float shaft = noise(float2(atan2(sun.y,sun.x)*21.,u*.6));
    c += float3(1.,.71,.32)*(.35*glow*glow+.93*exp(-14.*d)+.14*shaft*glow);
    c *= .78+.22*light-.14*dot(p,p);
    return mix(c,paper,smoothstep(.78,.989,u));
}

// Swept enamel bands echo the arcs of the mark.
float3 ribbons(float2 p,float t,bool dark) {
    float2 q = p - float2(.41+.14*sin(.4*t),.26+.1*cos(t*.68));
    float a = atan2(q.y,q.x);
    float r = length(q*float2(.78,1.))+.058*sin(3.*a+t*.44);
    float3 c = dark ? mix(ink*.38,forest*.8,exp(-2.9*r)) : mix(paper,float3(.76,.91,.8),exp(-2.*r));
    for(int k=0;k<6;k++) {
        float f = float(k);
        float h = r-.34-.095*f-.09*sin(a+f*.32+t*.37);
        float gleam = pow(.5+.5*cos(a*2.+t*.74-f*.44),4.);
        float3 tint = mix(float3(.009,.22,.22),float3(.53,.94,.38),.5+.5*sin(f*.82+t*.31));
        float3 band = tint*(.34+.52*gleam+.3*exp(-14.*abs(h)));
        band += (.12+.39*gleam)*exp(-abs(h)*360.);
        c = mix(c,band,smoothstep(-.002,.003,h)*.93);
    }
    float mask = smoothstep(-.35,.49,p.x+.32*p.y);
    return dark ? mix(ink*.45,c,.09+.91*mask) : mix(paper,c,.035+.22*mask);
}

float aspect(Plate image) { return float(image.get_width()) / float(image.get_height()); }

void typeLayer(thread float3 &c, Plate image, float2 p, float2 center, float w, float alpha) {
    float2 uv = (p-center)/float2(w,w/aspect(image))+.5;
    if (all(uv>=0.) && all(uv<=1.)) {
        float4 v = image.sample(linearSample,uv);
        c = mix(c,v.rgb,v.a*alpha);
    }
}

void panel(thread float3 &c, Plate image, float2 p, float2 center, float width,
           float tilt, float opacity, Plate controls) {
    float2 size = float2(width,width/aspect(image));
    float2 q = p-center;
    q /= max(.35,1.+tilt*q.x/1250.);
    q.x *= sqrt(1.+tilt*tilt);
    float radius = width*(aspect(image)>2.5 && aspect(image)<2.6 ? .033 : .013);
    float2 b = abs(q)-.5*size+radius;
    float edge = min(max(b.x,b.y),0.)+length(max(b,0.))-radius;
    c *= 1.-.26*exp(-max(0.,edge-q.y*.12)/53.);
    if (edge > 1.) return;
    float2 uv = q/size+.5;
    float4 card = image.sample(linearSample,uv);
    float3 color = card.rgb;
    if(opacity>0.) {
        float4 native = controls.sample(linearSample,uv);
        color = mix(color,native.rgb,opacity*native.a);
    }
    color += .08*exp(-abs(edge)*.42);
    c = mix(c,color,1.-smoothstep(-1.,1.,edge));
}

kernel void frame(device uchar4 *out [[buffer(0)]], constant float *args [[buffer(1)]],
                  array<Plate,10> tex [[texture(0)]], uint2 xy [[thread_position_in_grid]]) {
    float t=args[0], s=args[1], duration=args[2], id=args[3];
    float2 size=float2(args[4],args[5]);
    float2 p=(float2(xy)+.5-size*.5)*1080./min(size.x,size.y);
    bool v=size.x<size.y;
    float phase=s/duration;
    float3 c;
    if (id==-4.) {
        c=valley((p-float2(335,0))/1100.,2.35,tex[0]);
        c=mix(c,ink*.54,.78*(1.-smoothstep(-850.,125.,p.x)));
        typeLayer(c,tex[1],p,float2(-674,-221),161.,1.);
        float4 word = tex[2].sample(linearSample,(p-float2(-360,-221))/float2(362.,362./aspect(tex[2]))+.5);
        if(abs(p.x+360.)<181. && abs(p.y+221.)<181./aspect(tex[2])) c=mix(c,paper,word.a);
        float2 uv = (p-float2(-441,-37))/float2(621.,621./aspect(tex[3]))+.5;
        if(all(uv>0.) && all(uv<1.)) c=mix(c,paper,tex[3].sample(linearSample,uv).a);
    } else if (id==-1. || id==-5. || id==-6.) {
        float time = id==-5. ? .22+phase*1.45 : id==-6. ? 4.1+4.9*phase : (v?0.:2.1)+(v?9.:6.9)*phase;
        float pan = v?.12:(id==-5.?2.25:.15);
        c=valley(p/(v?1960.:1080.),time,tex[0],pan);
    } else if(id==-2. || id==-3.) {
        bool end=id==-3.;
        float pull=exp(-9.*s);
        float2 lock=p/(.95+.09*phase+.14*pull);
        c=mix(paper,ribbons(p/1130.,t,false),.43);
        float y=end?(v?-290.:-170.):-65.;
        if(v) {
            typeLayer(c,tex[1],lock,float2(0,y-100.),285.,1.);
            typeLayer(c,tex[2],lock,float2(0,y+185.),470.,1.);
        } else {
            typeLayer(c,tex[1],lock,float2(-263,y),225.,1.);
            typeLayer(c,tex[2],lock,float2(144,y),465.,1.);
        }
        typeLayer(c,tex[3],lock,float2(0,y+(v?366.:220.)+84.*pull),v?775.:806.,smoothstep(.08,.36,s));
        if(end) {
            typeLayer(c,tex[4],lock,float2(0,v?351.:261.),257.,smoothstep(.32,.62,s));
            typeLayer(c,tex[5],lock,float2(0,v?455.:345.),v?500.:424.,smoothstep(.5,.75,s));
        }
    } else {
        bool reverse=args[6]>.5;
        float dir=reverse?-1.:1.;
        float rise=exp(-11.*s);
        float ease=phase*.48+.52*smoothstep(0.,1.,phase);
        float push=reverse?1.-ease:ease;
        bool detail=id==1.;
        bool movie=id>=2.;
        float ratio=aspect(tex[6]);
        float2 pos;
        float w, titleY, labelY;
        bool side=detail && !v && ratio<1.5;
        bool inlineTitle=!v && !side && ratio<1.95;
        c=ribbons(float2(p.x+dir*phase*170.,p.y)/1050.,t*1.3,!detail);
        if(v) {
            pos=float2(0,210.-42.*ease);
            w=min(970.,925.*ratio)*(.91+.09*push);
            titleY=-456.;
            labelY=-589.;
        } else if(side) {
            pos=float2(225.+dir*12.*(ease-.5),0);
            w=min(1368.,996.*ratio)*(.98+.02*push);
            titleY=21.;
            labelY=-58.;
        } else {
            pos=float2(dir*40.*(ease-.5),inlineTitle?63.:90.);
            w=min(1540.,(inlineTitle?890.:766.)*ratio)*(.96+.04*push);
            titleY=inlineTitle?-460.:-381.;
            labelY=inlineTitle?titleY:-466.;
        }
        float tilt=dir*(.034*(1.-2.*phase)+rise*.012);
        pos.y+=rise*5.;
        float alpha=movie?(id==2.?1.-smoothstep(.58,.99,phase):0.):0.;
        if(id==3. && !v) {
            float fill=smoothstep(.49,.995,phase);
            w=mix(1424.,2040.,fill);
            pos*=1.-fill;
            tilt*=1.-fill;
        }
        panel(c,tex[6],p,pos,w,tilt,alpha,tex[7]);
        float titleH=v?105.:inlineTitle?62.:78.;
        float titleW=min(v?933.:side?390.:1470.,titleH*aspect(tex[9]));
        float labelW=aspect(tex[8])*(v?31.:24.);
        float labelX=side?-898.+labelW*.5:inlineTitle?-(titleW+35.)*.5:0.;
        float titleX=side?-898.+titleW*.5:inlineTitle?(labelW+35.)*.5:0.;
        float opacity=id==3.?1.-smoothstep(.44,.57,phase):1.;
        typeLayer(c,tex[8],p,float2(labelX,labelY),labelW,opacity);
        typeLayer(c,tex[9],p,float2(titleX+dir*12.*rise,titleY+8.*rise),
                  titleW,opacity*(1.-.65*rise));
        // A moving rim crosses the cut without masking the controls.
        float rim=(p.x-.19*p.y)/1080.+1.26-2.62*smoothstep(0.,.36,s);
        c+=float3(.11,.15,.08)*exp(-31.*abs(rim));
    }
    c += (hash(float2(xy)+fract(t)*30.)-.5)*.009;
    out[xy.y*uint(size.x)+xy.x]=uchar4(uchar3(saturate(c)*255.+.5),255);
}
