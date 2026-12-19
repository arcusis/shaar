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

// Flight coordinates use a 1080-point short edge. Each prop is a plane
// projected into the camera with an independent bank and yaw.
float aspect(Plate a) { return float(a.get_width())/float(a.get_height()); }
float2 spin(float2 q, float a) {
    return float2(q.x*cos(a)-q.y*sin(a),q.x*sin(a)+q.y*cos(a));
}
float ease(float t, float a, float b) { return smoothstep(a,b,t); }
void layer(thread float3 &c, Plate im, float2 p, float2 center, float w,
           float a=1., float yaw=0., float roll=0., bool card=false) {
    if(a<.001 || w<1.) return;
    float2 q=spin(p-center,roll);
    float z=1.+yaw*q.x/1600.;
    if(z<.25) return;
    q/=z;
    q.x*=sqrt(1.+yaw*yaw);
    float2 sz=float2(w,w/aspect(im));
    float2 uv=q/sz+.5;
    float edge=0.;
    if(card) {
        float r=min(34.,sz.y*.072);
        float2 b=abs(q)-sz*.5+r;
        edge=min(max(b.x,b.y),0.)+length(max(b,0.))-r;
        c*=1.-a*.37*exp(-max(0.,edge-q.y*.08)/39.);
        if(edge>1.)return;
    } else if(any(uv<0.)||any(uv>1.)) return;
    float4 v=im.sample(linearSample,uv);
    if(card) {
        v.rgb+=.18*exp(-abs(edge)*.67)+.055*abs(yaw)*smoothstep(.5,1.,uv.x-uv.y*.45);
        v.a*=1.-smoothstep(-1.,1.,edge);
    }
    c=mix(c,v.rgb,a*v.a);
}

// Polished glass profile beads with a softbox, rim and transmitted light.
void bead(thread float3 &c,float2 q,float radius,float3 pigment,float a=1.) {
    q/=radius;
    float r=length(q);
    if(r>2.)return;
    c+=pigment*.21*a*exp(-5.*abs(r-1.));
    if(r>=1.)return;
    float3 n=float3(q,sqrt(1.-r*r));
    float3 refl=reflect(float3(0,0,-1),n);
    float k=saturate(.5-.43*n.y-.21*n.x);
    float3 body=pigment*(.22+.68*k)+.17*float3(.28,.65,.58);
    body+=pow(saturate(dot(n,normalize(float3(.35,.74,.47)))),9.)*(.26+pigment*.6);
    body+=float3(.85,1.,.89)*pow(saturate(dot(refl,normalize(float3(-.55,-.69,.35)))),36.);
    body+=.65*exp(-abs(refl.y+.63)*42.)*smoothstep(-.4,.75,refl.x);
    body+=pow(1.-n.z,2.)*.76;
    c=mix(c,body,a*smoothstep(0.,1.8,(1.-r)*radius));
}

float3 space(float2 p,float t) {
    float2 q=p/1080.;
    float2 light=float2(.42*sin(t*.35),-.27+.18*cos(t*.21));
    float3 c=float3(.013,.039,.065)+float3(.016,.24,.22)*exp(-2.5*length(q-light));
    // Nested light reflected off the inner edge of the gateway.
    float2 path=spin(q-light*.28,.22*sin(.47*t));
    float arc=length(float2(path.x,min(path.y+.08,0.)*.77));
    float travel=arc-.046*t;
    float ridge=pow(.5+.5*cos(travel*39.),7.);
    float beam=exp(-abs(arc-.61-.13*sin(t*.6))*6.)*ridge;
    c+=float3(.065,.175,.102)*beam*(.35+.65*abs(path.x));
    float mist=noise(q*4.+float2(.09*t,0))+.4*noise(q*9.-.035*t);
    c+=float3(.012,.064,.05)*mist;
    // Flowing silk strands. Three tracks converge at the vanishing point.
    float2 f=spin(q,.2*sin(t*.26));
    for(int j=0;j<3;++j) {
        float i=float(j);
        float h=f.y-(i-1.)*.24-.23*sin(3.1*f.x+t*.47+i*.92);
        float width=.055+.14*abs(cos(2.*f.x+t*.3+i));
        float m=h/width;
        float wave=.5+.5*cos(48.*m+f.x*12.-t*1.6);
        float glow=exp(-abs(m)*1.75)*(.23+.16*wave)+.3*exp(-abs(m)*37.);
        c+=mix(float3(.04,.44,.46),float3(.71,.96,.31),i*.5)*glow*(.4+.39*sin(f.x*4.+t*.65+i));
    }
    for(int k=0;k<3;k++) {
        float z=float(k);
        float2 cell=q*(8.+7.*z)+float2(.33*t,z+.083*t);
        float seed=hash(floor(cell));
        float d=length(fract(cell)-.16-.68*float2(seed,fract(seed*27.)));
        c+=float3(.87,1.,.71)*exp(-d*d*1700.)*pow(seed,6.)*.62;
    }
    return c;
}

kernel void frame(device uchar4 *out [[buffer(0)]], constant float *args [[buffer(1)]],
                  array<Plate,31> tex [[texture(0)]], uint2 xy [[thread_position_in_grid]]) {
    float t=args[0];
    float2 size=float2(args[1],args[2]);
    bool v=size.y>size.x, poster=args[3]>.5;
    float2 p=(float2(xy)+.5-size*.5)*(1080./min(size.x,size.y));
    float W=v?960.:1510.;
    float3 mint=float3(.13,.92,.61),blue=float3(.21,.58,1.),gold=float3(1.,.65,.14);
    float3 c=space(p,t);
    if(t<14. || poster) {
        float align=ease(t,6.7,10.65);
        float open=ease(t,8.2,11.5);
        if(open>0.) c=mix(c,valley(p/1080.,(t-9.)*1.8,tex[0]),open);
        for(int j=23;j>=0;--j) {
            float i=float(j),seed=hash(float2(i,3.2));
            float z=.98+i*.119-.052*t;
            float ang=2.4*i+.24*t;
            float2 q=float2((v?390.:710.)*cos(ang), (v?820.:470.)*sin(ang*1.35));
            q+=float2(165.*sin(i+t*.56),81.*cos(t+i));
            q/=z;
            float side=j%2==0?1.:-1.;
            float trail=fract(i*.127-.38*t);
            // Newly distant props fade in at either side of the path.
            float edgeFade=smoothstep(0.,.17,trail)*(1.-smoothstep(.83,1.,trail));
            float2 lane=float2(side*(v?520.:1010.)*trail,410.*trail*trail-28.);
            // Keep a readable prompt in the eddy before the cards line up.
            if(j==0) q=mix(q,float2(0.,32.*sin(t)),ease(t,.1,1.9)*(1.-ease(t,3.2,5.3)));
            q=mix(q,lane,align);
            float w=mix((j%3==0?505.:355.)/z,35.+310.*trail,align);
            float a=(1.-ease(t,10.1,11.72))*(1.-.48*float(j)/24.)*mix(1.,edgeFade,ease(t,6.65,7.22));
            float yaw=mix(.64*sin(i+.71*t),side*.86,align);
            float roll=(seed-.5)*(.75-.66*align);
            if(j%5==1 || j==4) bead(c,q,w*.21,j%2==0?mint:gold,a);
            else {
                uint slot=j%6==0?14:j%6==2?15:j%6==3?12:j%6==4?7:10;
                layer(c,tex[slot],p,q,w,a,yaw,roll,true);
            }
        }
        if(poster) {
            c=valley(p/1080.,2.13,tex[0],1.45);
            for(int i=0;i<3;i++) {
                float f=float(i);
                float2 center=float2(-638.+f*270.,208.-f*94.);
                layer(c,tex[i==0?6:i==1?7:8],p,center,490.-f*45.,1.,-.42,.12-.045*f,true);
            }
            layer(c,tex[1],p,float2(-705,-278),129.);
            layer(c,tex[2],p,float2(-481,-278),258.);
        }
    } else if(t<16. || t>=64.) {
        bool end=t>=64.;
        float s=end?t-66.:t-14.;
        float reveal=ease(s,-.08,.45);
        c=paper;
        if(s<0.)c=valley(p/1080.,(2.+s)*4.5,tex[0],-1.);
        if(s>=0.) {
            float echo=length((p-float2(0,270.))/1080.)-s*.38;
            c-=float3(.135,.034,.082)*exp(-abs(echo)*11.)*(1.-ease(s,1.,3.));
        }
        float y=end?-119.:0.;
        float2 lock=p/(1.+.14*exp(-max(0.,s)*5.)+.022*s);
        layer(c,tex[1],lock,float2(-253,y),213.,reveal);
        layer(c,tex[2],lock,float2(139,y),455.,reveal);
        if(end) {
            layer(c,tex[3],p,float2(0,100),v?842.:892.,ease(s,.48,1.1));
            layer(c,tex[4],p,float2(0,253),266.,ease(s,v?1.35:2.26,v?1.8:2.74));
            layer(c,tex[5],p,float2(0,348),452.,ease(s,v?1.8:2.75,v?2.35:3.3));
        }
    } else {
        c=mix(paper,c,ease(t,16.,16.8));
        float2 origin=float2(0);
        if(t<28.) {
            float enter=ease(t,16.,17.3), click=ease(t,20.92,21.53);
            float order=ease(t,22.4,24.);
            float zoom=ease(t,25.28,25.99);
            for(int j=0;j<2;j++) {
                float k=float(j), sign=k*2.-1.;
                float active=j==0?1.-click:click;
                float angle=.46*sin(t*1.4+k*3.)*(1.-order);
                float2 loc=float2(sign*(v?0.:186.)+angle*96.,sign*(v?294.:177.)+24.*sin(t+k));
                loc=mix(loc,float2(v?0.:sign*405.,v?sign*415.:0.),order);
                float w=(v?725.:810.)*(.79+.21*active)*(1.-.32*order);
                float preview=ease(t,18.,19.17)*(1.-ease(t,22.25,23.26));
                loc=mix(loc,float2(sign*(v?220.:299.),v?-514.:-393.),preview);
                w=mix(w,v?405.:511.,preview);
                float a=enter*(1.-ease(t,25.15,25.46));
                if(order>0.)layer(c,tex[26+j],p,loc+float2(0,98.),v?418.:492.,order*a,sign*.19*(1.-zoom),0.,true);
                loc.y-=order*(v?284.:325.);
                layer(c,tex[12+j],p,loc,w,a,angle,.045*angle,true);
                float2 beadPos=loc+float2(sign*(v?0.:w*.59+100.),v?-238.:0.);
                bead(c,p-beadPos,148.-66.*enter+22.*active,j==0?mint:blue,a*(1.-order)*(1.-preview));
            }
            float preview=ease(t,18.81,19.33)*(1.-ease(t,22.05,22.46));
            float2 shelf=float2(0,v?0.:94.);
            float hero=v?955.:1250.;
            layer(c,tex[6],p,shelf-float2(1100.*click,0),hero,preview*(1.-click),-.16*click,0.,true);
            layer(c,tex[7],p,shelf+float2(1100.*(1.-click),0),hero,preview*click,.16*(1.-click),0.,true);
            float2 tap=float2(v?225.:321.,v?-506.:-383.);
            float2 under=float2(mix(v?-220.:-299.,v?220.:299.,click),v?-436.:-311.);
            float2 bar=abs(p-under);
            c+=mint*preview*exp(-.035*max(bar.x-132.,0.)-.22*bar.y);
            layer(c,tex[29],p,tap+float2(274.,190.)*(1.-ease(t,19.72,20.91)),110.-18.*sin(click*3.14),ease(t,19.5,20.)*(1.-ease(t,21.2,21.75)));
            c+=.6*mint*exp(-.1*abs(length(p-tap)-click*233.))*sin(3.14159*click);
            layer(c,tex[7],p,origin,W*(.68+.32*zoom+.02*sin(t)),zoom,-.24*(1.-zoom),0.,true);
        } else if(t<33.) {
            float split=ease(t,28.17,30.2);
            float exit=ease(t,32.35,33.);
            float w=W*(1.+.026*sin(t)-.22*exit);
            // A traveling seam reveals the two live Chromium panes.
            float seam=(p.x/w+.5)-(1.08-1.16*split);
            layer(c,tex[7],p,origin,w,1.-exit,0.,0.,true);
            layer(c,tex[8],p,origin,w,(1.-exit)*smoothstep(-.03,.03,seam),0.,0.,true);
            if(abs(p.y)<w*.31)c+=mint*exp(-abs(seam)*145.)*sin(split*3.14159);
        } else if(t<43.) {

            float swap=ease(t,40.62,41.55);
            float end=ease(t,42.42,43.);
            float fav=ease(t,37.55,38.55);
            float2 dock=float2(v?0.:366.,v?205.:0.);
            float show=ease(t,34.3,35.45)*(1.-end);
            for(int j=0;j<2;j++) {
                float s=j==0?1.-swap:swap;
                float shift=(j==0?-1.:1.)*(1.-s)*1040.;
                float2 loc=dock+(v?float2(shift,0.):float2(0.,shift));
                layer(c,tex[26+j],p,loc,714.-64.*s,show*s,.11*sin(t),0.,true);
            }
            float2 center=float2(v?0.:-413.,v?-486.:0.);
            float intro=ease(t,33.,33.6);
            for(int j=0;j<3;j++){
                float i=float(j)-1.,a=ease(t,34.36+.32*i,35.73+.34*i);
                float2 start=float2(i*(v?310.:475.),79.*i*i+(v?160.:0.));
                float2 to=dock+float2(-218.,-21.+i*61.);
                float2 q=mix(start,to,a)+float2(0.,-147.*sin(a*3.14159));
                bead(c,p-q,mix(v?131.:195.,20.,a),j==0?blue:j==1?mint:gold,intro*(1.-a));
                layer(c,tex[16],p,q,mix(v?138.:212.,25.,a),intro*(1.-a),.27*i);
            }
            float2 title=float2(center.x*ease(t,33.85,34.49),mix(v?-324.:-365.,center.y,ease(t,35.18,35.85)));
            layer(c,tex[24],p,title,v?392.:425.,intro*(1.-fav));
            layer(c,tex[25],p,center,v?742.:675.,fav*(1.-end));
            float pulse=fract(t*.68);
            float2 favPoint=dock+float2(swap*153.-75.,-342.);
            float rr=length(p-favPoint);
            c+=mint*.5*exp(-abs(rr-106.*pulse)*.13)*sin(3.14159*pulse)*fav*(1.-end);
            float2 star=center+float2(0,v?-168.:-205.);
            layer(c,tex[17],p,star,133.+33.*sin(t*3.),fav*(1.-end));
        } else if(t<57.) {
            float tap=ease(t,44.8,45.25), planes=ease(t,45.3,46.8);
            float key=ease(t,48.48,49.4), back=ease(t,50.54,51.41);
            float site=ease(t,53.47,54.12), fade=1.-ease(t,56.4,57.);
            float stack=planes*(1.-back);
            for(int j=0;j<2;j++) {
                float sign=j==0?-1.:1.;
                float2 center=float2(sign*(v?0.:200.)*stack,sign*(v?397.:289.)*stack);
                float visibility=(j==0?ease(t,43.,43.55):stack)*(1.-ease(t,53.01,53.54));
                float w=(v?951.:1450.)*(1.-.31*stack);
                float angle=.23*sin(t)*stack;
                float choose=tap*(1.-ease(t,52.24,52.94));
                layer(c,tex[18],p,center,w,visibility*(1.-choose),angle,0.,true);
                layer(c,tex[19],p,center,w,visibility*choose,angle,0.,true);
                layer(c,tex[12+j],p,center-float2(w*.331,w*.18),w*.33,visibility*stack,angle,0.,true);
            }
            float2 aim=float2((v?364.:542.),48.);
            float point=ease(t,43.7,44.33)*(1.-ease(t,45.,45.47))+ease(t,51.41,51.8)*(1.-ease(t,52.52,53.));
            layer(c,tex[29],p,aim+float2(91.,109.)*(1.-point),98.,point);
            float move=ease(t,46.,47.65);
            float2 route=mix(float2(-599.,-289.),float2(-199.,289.),move);
            route.x+=398.*sin(move*3.14159);
            route*=1.-key;
            float alpha=stack*(1.-ease(t,47.39,47.72));
            layer(c,tex[28],p,route,192.+80.*sin(3.14*move),alpha);
            bead(c,p,138.,mint,key*stack);
            layer(c,tex[20],p,origin,175.,key*stack);
            layer(c,tex[11],p,origin,W*(.76+.24*site+.02*sin(t)),site*fade,.13*sin(t),0.,true);
        } else {
            float start=ease(t,57.,57.42), pick=ease(t,57.78,58.47);
            float paste=ease(t,60.7,61.48);
            float w=W*(.95+.07*pick);
            layer(c,tex[30],p,origin,w,start*(1.-pick)*(1.-paste),0.,0.,true);
            layer(c,tex[9],p,origin,w,pick*(1.-paste),0.,0.,true);
            float2 aim=mix(float2(-.19,.03),float2(.285,-.159),ease(t,58.95,60.3))*w;
            aim+=float2(185.,-98.)*(1.-ease(t,57.15,57.86));
            float2 cross=abs(p-aim);
            if(max(cross.x,cross.y)<39. && min(cross.x,cross.y)<2.5) c=mix(c,paper,start*(1.-pick));
            layer(c,tex[29],p,aim+float2(22.,23.),81.,pick*(1.-paste));
            if(t>63.55)c=mix(c,valley(p/1080.,0.,tex[0],-1.),ease(t,63.55,64.));
            float a=paste*(1.-ease(t,63.67,64.));
            float width=W*(.86+.14*paste);
            layer(c,tex[23],p,float2(0,v?-458.:-399.),526.,a);
            layer(c,tex[21],p,float2(0,54.),width,a,0.,0.,true);
            float2 line=float2(.106*width,54.+.103*width);
            float2 uv=(p-line)/width;
            float row=clamp(floor((uv.y+.077)*19.5),0.,2.);
            float chars=(t-61.21)*1.82-row;
            if(uv.x<.662*(chars-.5))layer(c,tex[22],p,line,.662*width,a);
        }
    }
    c+=(hash(float2(xy)+fract(t)*30.)-.5)*.009;
    out[xy.y*uint(size.x)+xy.x]=uchar4(uchar3(saturate(c)*255.+.5),255);
}
