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
           float tilt, float time, Plate land, bool movie=false) {
    float2 size = float2(width,width/aspect(image));
    float2 q = p-center;
    q /= max(.35,1.+tilt*q.x/1250.);
    q.x *= sqrt(1.+tilt*tilt);
    float radius = min(width*.038,40.);
    float2 b = abs(q)-.5*size+radius;
    float edge = min(max(b.x,b.y),0.)+length(max(b,0.))-radius;
    c *= 1.-.26*exp(-max(0.,edge-q.y*.12)/53.);
    if (edge > 1.) return;
    float2 uv = q/size+.5;
    float4 card = image.sample(linearSample,uv);
    float3 color = card.rgb;
    if(movie) {
        float3 clip = valley(q/size.y,time,land);
        float overlay = smoothstep(.25,.65,time)*(1.-smoothstep(2.2,3.2,time));
        color = mix(clip*(1.-.25*overlay),color,card.a*overlay);
    }
    color += .08*exp(-abs(edge)*.42);
    c = mix(c,color,1.-smoothstep(-1.,1.,edge));
}

kernel void frame(device uchar4 *out [[buffer(0)]], constant float *args [[buffer(1)]],
                  array<Plate,11> tex [[texture(0)]], uint2 xy [[thread_position_in_grid]]) {
    float t=args[0], s=args[1], duration=args[2], id=args[3];
    float2 size=float2(args[4],args[5]);
    float2 p=float2(xy)+.5-size*.5;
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
    } else if (id==-1.) {
        c=valley(p/(v?1960.:1080.),phase*9.,tex[0],v?.24:1.);
    } else if(id==-2.) {
        bool end=t>20.;
        float settle=exp(-5.*s);
        c=paper-float3(.075,.016,.046)*smoothstep(.1,1.,length(p/1100.));
        float y=end?(v?-290.:-170.):-65.;
        float fade=smoothstep(0.,.5,s);
        if(v) {
            typeLayer(c,tex[1],p,float2(0,y-100.),285.+70.*settle,fade);
            typeLayer(c,tex[2],p,float2(0,y+185.),470.,fade);
        } else {
            typeLayer(c,tex[1],p,float2(-263,y),225.+50.*settle,fade);
            typeLayer(c,tex[2],p,float2(144,y),465.,fade);
        }
        typeLayer(c,tex[3],p,float2(0,y+(v?366.:220.)+44.*exp(-4.*s)),v?775.:806.,smoothstep(.34,.96,s));
        if(end) {
            typeLayer(c,tex[4],p,float2(0,v?351.:261.),257.,smoothstep(.92,1.42,s));
            typeLayer(c,tex[5],p,float2(0,v?455.:345.),v?500.:424.,smoothstep(1.1,1.6,s));
        }
    } else {
        bool dark=id!=0. && id!=3. && id!=5.;
        float drift=sin(phase*3.14159);
        float enter=exp(-6.*s);
        float tilt=.43*enter+.17*cos(phase*3.);
        bool center=v || id==1. || id==7. || id==6.;
        float2 anchor = v ? float2(0,157) : center ? float2(0,163) : float2(430,0);
        float2 q=p-float2(0,enter*165.);
        c=ribbons(p/1080.,t,dark);
        if(id==0.) {
            panel(c,tex[7],q,anchor+float2(48.,-84.),706.+49.*phase,-tilt,s,tex[0]);
            panel(c,tex[6],q,anchor+float2(-149.+48.*drift,205.+300.*enter),496.+54.*drift,tilt,s,tex[0]);
        } else if(id==1.) {
            float macro = 1.-smoothstep(.09,.42,phase);
            float2 focus = anchor+float2(v?300.:525.,v?174.:235.)*macro;
            panel(c,tex[6],q,focus,(v?938.:1260.)*(.92+.08*drift+.94*macro),tilt*.52,s,tex[0]);
        } else if(id==2.) {
            panel(c,tex[7],q,anchor+float2(0,80.),670.+55.*phase,-tilt,s,tex[0]);
            panel(c,tex[6],q,anchor+float2(110.+50.*cos(phase*3.),-281.+26.*drift),294.,tilt,s,tex[0]);
        } else if(id==3. || id==4.) {
            panel(c,tex[6],q,anchor,745.+79.*phase,tilt,s,tex[0]);
        } else if(id==5.) {
            panel(c,tex[7],q,anchor+float2(-195.,-66.),385.,-.29,s,tex[0]);
            panel(c,tex[6],q,anchor+float2(180.+240.*enter,52.),466.+48.*drift,tilt,s,tex[0]);
        } else if(id==6.) {
            float expand=smoothstep(.59,1.,phase);
            panel(c,tex[6],p,anchor*(1.-expand),mix(v?934.:1040.,v?3450.:1930.,expand),
                  tilt*(1.-expand),phase*9.,tex[0],true);
        }
        float y=v?-445.:center?-339.:-45.;
        if(id==7.) y=-38.;
        float maxWidth=v?915.:center?1300.:743.;
        float titleW=min(maxWidth,(v?111.:center?103.:101.)*aspect(tex[9]));
        float detailW=min(maxWidth,(v?41.:36.)*aspect(tex[10]));
        float labelW=aspect(tex[8])*(v?29.:24.);
        float x=center?0.:-829.;
        float alpha=id==6.?1.-smoothstep(.49,.62,phase):1.;
        typeLayer(c,tex[8],p,float2(center?0.:x+labelW*.5,y-125.),labelW,alpha);
        typeLayer(c,tex[9],p,float2(center?0.:x+titleW*.5,y+55.*enter),titleW,alpha*(.38+.62*smoothstep(0.,.35,s)));
        typeLayer(c,tex[10],p,float2(center?0.:x+detailW*.5,y+133.+70.*enter),detailW,alpha*smoothstep(.28,.66,s));
    }
    c += (hash(float2(xy)+fract(t)*30.)-.5)*.009;
    out[xy.y*uint(size.x)+xy.x]=uchar4(uchar3(saturate(c)*255.+.5),255);
}
