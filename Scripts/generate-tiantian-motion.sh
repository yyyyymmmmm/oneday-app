#!/bin/bash
# Generate Tiantian's 3D turn and wingbeat atlases on macOS.
# Requires Xcode Command Line Tools and libpng (brew install libpng).
# From the project root:
#   bash Scripts/generate-tiantian-motion.sh [source.png] [output-directory]
# The only input art is the in-repo 1254-square Tiantian image. The source is read-only.
# Output: 6-column RGBA atlases, 192px cells, top-left origin, row-major order.
# Spin: 30 frames at i/30 (1.08s). Flight: 24 frames at i/24 (0.63s).
# Both share frame 0. Keep centers aligned. The 1254-unit art board occupies
# 1254/1600 of the frame extent. Light/dark contact sheets are for review only.
set -euo pipefail
src="${1:-App/Resources/Assets.xcassets/Tiantian.imageset/Tiantian.png}"
out="${2:-build/tiantian-motion}"
[[ -f "$src" ]] || { echo "Could not find input: $src" >&2; exit 1; }
src="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
png="${LIBPNG_PREFIX:-$(brew --prefix libpng)}"
mkdir -p "$out"
cd "$out"
scratch="$(mktemp -d "$PWD/.tiantian-XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CLANG_MODULE_CACHE_PATH="$scratch/modules"
clang++ -x c++ -std=c++17 -O3 -ffast-math -I"$png/include" -L"$png/lib" -lpng -o "$scratch/render" - <<'CPP'
#include <algorithm>
#include <cmath>
#include <png.h>
#include <vector>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <atomic>
using namespace std;
constexpr double PI=3.141592653589793;
constexpr int SS=4, size1=192, W=size1*SS, cols=6, rows=5, frames=cols*rows, width=cols*size1, height=rows*size1;
struct V {
 double x,y,z;
 V(double X=0,double Y=0,double Z=0):x(X),y(Y),z(Z){}
 V operator+(V a)const{return V(x+a.x,y+a.y,z+a.z);}
 V operator-(V a)const{return V(x-a.x,y-a.y,z-a.z);}
 V operator*(double k)const{return V(x*k,y*k,z*k);}
 double dot(V a)const{return x*a.x+y*a.y+z*a.z;}
 V cross(V a)const{return {y*a.z-z*a.y,z*a.x-x*a.z,x*a.y-y*a.x};}
 V unit()const{return *this*(1/sqrt(dot(*this)+1e-12));}
 V yaw(double a)const{return {x*cos(a)+z*sin(a),y,z*cos(a)-x*sin(a)};}
 V roll(double a)const{return {x*cos(a)-y*sin(a),y*cos(a)+x*sin(a),z};}
};
double sat(double t){return max(0.,min(1.,t));}
double smooth(double a,double b,double t){t=sat((t-a)/(b-a));return t*t*(3-2*t);}
V mix(V a,V b,double t){return a+(b-a)*sat(t);}
using Path=vector<V>;
V curve(const Path& p,double t,bool closed=false){
 int n=int(p.size()); t=sat(t)*(closed?n:n-1); int i=int(t);t-=i;
 auto a=[&](int k){return p[closed?(i+k+n)%n:clamp(i+k,0,n-1)];};
 return a(0)+((a(1)-a(-1))+(a(-1)*2-a(0)*5+a(1)*4-a(2)+(a(0)*3-a(-1)-a(1)*3+a(2))*t)*t)*(.5*t);
}
struct RGBA {unsigned char r,g,b,a;};
vector<RGBA> original,atlas(width*height);
bool flight=false;
int sw,sh;
V texture(V q,V fallback){
 int x=clamp(int(q.x*sw/1254),0,sw-1),y=clamp(int(q.y*sh/1254),0,sh-1);
 auto a=original[x+sw*y]; return mix(fallback,{double(a.r),double(a.g),double(a.b)},smooth(100,250,a.a));
}
void save(const char* path, const vector<RGBA>& p,int w,int h){
 png_image img{};img.version=PNG_IMAGE_VERSION;img.width=w;img.height=h;img.format=PNG_FORMAT_RGBA;
 if(!png_image_write_to_file(&img,path,0,p.data(),0,nullptr))abort();
}
struct Vertex { V p,c; };
struct Pt { V rest,p,c; double u,v; };
struct Renderer {
 int frame; double a,phase;
 vector<float> depth=vector<float>(W*W,-1e9);
 vector<V> light=vector<V>(W*W);
 Renderer(int i):frame(i),a(flight?0:2*PI*i/frames),phase(flight?PI*i/12.:2*a){}
 V project(V p)const{
   V q=(p-V(627,627,0)).yaw(a);
   // Soft mid-turn bank. No plunge into the bezel on side views.
   q=q.roll(.035*sin(a));
   q.y+=flight?(-10*sin(phase)+4*sin(2*phase)):0;
   return q;
 }
 void tri(Vertex a,Vertex b,Vertex c){
   V p=a.p, u=b.p-p,v=c.p-p;
   double det=u.x*v.y-u.y*v.x;
   if(abs(det)<1e-6)return;
   double inv=1/det;
   int l=max(0,int(ceil(min({p.x,b.p.x,c.p.x})))),r=min(W-1,int(floor(max({p.x,b.p.x,c.p.x}))));
   int t=max(0,int(ceil(min({p.y,b.p.y,c.p.y})))),d=min(W-1,int(floor(max({p.y,b.p.y,c.p.y}))));
   for(int y=t;y<=d;y++)for(int x=l;x<=r;x++){
      double h=x-p.x,k=y-p.y;
      double f=(h*v.y-k*v.x)*inv,g=(k*u.x-h*u.y)*inv;
      if(f< -1e-7||g< -1e-7||f+g>1.0000001)continue;
      int i=x+y*W; double z=p.z+f*u.z+g*v.z;
      if(z<=depth[i])continue;
      depth[i]=float(z); light[i]=a.c+(b.c-a.c)*f+(c.c-a.c)*g;
   }
 }
 template<class F,class H>void mesh(int nx,int ny,F surface,H shade,bool invert=false){
   vector<Pt> points((nx+1)*(ny+1));
   vector<Vertex> vs(points.size());
   auto ix=[&](int x,int y){return x+y*(nx+1);};
   for(int y=0;y<=ny;y++)for(int x=0;x<=nx;x++){
     auto q=surface(double(x)/nx,double(y)/ny);
     q.p=project(q.p);points[ix(x,y)]=q;
   }
   for(int y=0;y<=ny;y++)for(int x=0;x<=nx;x++){
      auto q=points[ix(x,y)];
      V dx=points[ix(x==nx?1:x+1,y)].p-points[ix(x==0?nx-1:x-1,y)].p;
      V dy=points[ix(x,min(ny,y+1))].p-points[ix(x,max(0,y-1))].p;
      V n=(invert?dy.cross(dx):dx.cross(dy)).unit();
      V rgb=shade(q,n);
      double scale=W/1600.;
      vs[ix(x,y)]={{W*.5-.5+scale*q.p.x,W*.5-.5+scale*q.p.y,q.p.z},rgb};
      if(x&&y){tri(vs[ix(x-1,y-1)],vs[ix(x,y-1)],vs[ix(x,y)]);
        tri(vs[ix(x-1,y-1)],vs[ix(x,y)],vs[ix(x-1,y)]);}
   }
 }
 V blue(V n,V q,double trim=0)const{
    double lam=sat(n.dot(V(-.55,-.70,.46).unit()));
    double refl=sat(n.dot(V(-.3,-.4,.86).unit()));
    double rim=pow(sat(1-abs(n.z)),3.4);
    V c=mix({7,40,134},{48,130,255},.18+lam*.8+trim);
    c=c+V(30,45,45)*pow(refl,8)+V(83,104,103)*rim+V(30,70,83)*pow(lam,8);
    return c;
 }
 // Rounds a hand-authored, closed cross section about its own volume.
 enum Kind { Head, Chest, Feather, Foot, Beak, Neckerchief, Crest, Tail };
 void piece(Kind k,V center,double radius,Path outline,int wing=0,int layer=0){
    bool face=k==Head;
    int u=face?420:k==Chest?200:k==Feather?144:90;
    int v=face?200:k==Chest?108:k==Feather?58:48;
    auto shape=[&](double t,double s){
      double ph=(s-.5)*PI, r=cos(ph), zn=sin(ph);
      V edge=curve(outline,t,true);
      V q=center+(edge-center)*r;
      q.z+=radius*zn;
      if(face && zn>0) {
        // Convex ocular mass and cheek pads, distinct from the keratin bill.
        for(V eye:{V(525,603),V(857,516)}) {
          V delta=q-eye; q.z+=19*exp(-delta.x*delta.x/3200-delta.y*delta.y/5000);
        }
      }
      V p=q;
      if(wing){
         V pivot(wing>0?858:506,812,-16);
         double wave=(sin(phase-.085*layer)-sin(-.085*layer));
         double amplitude=wing>0?(.735-.335*wave):(flight?.83:.64);
         double angle=-wing*(amplitude*wave+.08*sin(a));
         p=pivot+(q-pivot).roll(angle).yaw(wing*((wing>0?-.10:.16)*wave+.08*(1-cos(2*a))));
         p.y+=8*sin(phase);
         if(wing>0) {
           // Right wing starts elevated: keep its leading edge in front of the cheek.
           p.z+=max(0.,wave)*116+34;
           p.x+=max(0.,wave)*44;
         } else p.z+=80*max(0.,wave);
      }else if(k==Tail) {
         V pivot(524,988,-167);
         p=pivot+(q-pivot).roll(.01*sin(2*a)).yaw(.05*sin(a)); p.z=p.z*.41-63;
      }else if(k==Crest){
         V pivot(673,256,76);
         p=pivot+(q-pivot).roll(.02*sin(2*a));
      }
      return Pt{q,p,{},r,zn};
    };
    auto shade=[&](Pt pt,V n){
      V q=pt.rest;double z=pt.v;
      if(k==Head||k==Chest) {
        V normal=V((q.x-center.x)/(k==Head?395:255),(q.y-center.y)/(k==Head?313:205),z)
             .yaw(a).roll(.035*sin(a)).unit();
        n=mix(n,normal,smooth(.1,-.5,z)).unit();
      }
      double lam=sat(n.dot(V(-.55,-.72,.55).unit()));
      double rim=pow(sat(1-abs(n.z)),3.2);
      V b=blue(n,q);
      V wool=mix({180,175,196},{255,253,255},.37+lam*.69)+V(32,32,31)*rim;
      V underside=mix({144,59,20},{255,173,79},.43+lam*.7)+V(44,52,44)*rim;
      V c=b;
      double weight=smooth(-.1,.44,z);
      if(k==Head) {
        double cheek=smooth(.02,.29,z)*smooth(351,717,q.y);
        c=mix(b,wool,cheek);
        // Leave the wing joint and loose fur outside the facial UV domain.
        double under=smooth(853,967,q.x)*smooth(760,845,q.y+(q.x-867)*.72);
        V uv=texture(q,c);
        if(under>.1 && uv.z>uv.x+53) uv=mix(wool,b,smooth(.21,-.05,z));
        c=mix(c,uv,smooth(-.04,.17,z));
        c=c*(1-.21*smooth(580,815,q.y)*smooth(.2,-.36,z));
      }else if(k==Chest){
        c=mix(b,wool,smooth(-.05,.51,z));
        V uv=texture(q,c);
        if(uv.z-uv.x>50 || uv.x-uv.z>60) uv=mix(b,wool,smooth(.25,.64,z));
        c=mix(c,uv,weight);
        c=c*(1-.30*smooth(879,733,q.y));
      }else if(k==Foot||k==Beak){
        V uv=texture(q,underside);
        if(k==Foot&&(uv.x<uv.z+60))uv=underside;
        c=mix(underside,uv,weight);
      }else {
        if(k==Crest||k==Tail||k==Feather) {
          V uv=texture(q,b);
          if(uv.z<uv.x+57)uv=b;
          if(k==Feather && wing>0)
             uv=mix(b,uv,smooth(875,968,q.x));
          c=mix(b,uv,smooth(.03,.3,z));
          if(k==Feather)c=c*(1-.09*layer);
        }else if(k==Neckerchief){
          c=mix(b,texture(q,b),weight);
        }
      }
      return c+V(32,37,41)*rim;
    };
    mesh(u,v,shape,shade);
 }
 // Axes use the original design coordinates (x right, y down, z toward camera).
 // Each piece lofts a closed spline about a depth axis. Tufts, shoulders,
 // feather layers, neck folds, toes and the beak have their own 3D contours.
 void draw(){
   piece(Tail,{333,1080,-316},29,{{103,1186,-568},{180,1109,-500},{322,1033,-356},{421,961,-194},{522,910,-107},{516,1010,-130},{425,1082,-230},{298,1107,-375},{201,1127,-475}});
   piece(Tail,{346,1149,-276},24,{{180,1238,-500},{262,1191,-416},{330,1108,-333},{365,1031,-279},{508,949,-102},{515,1046,-93},{415,1144,-175},{295,1212,-343}});
   for(int side=0;side<2;side++)for(int j=0;j<3;j++){
     double x=(side?652:479)+j*22, y=(side?1120:1097)-abs(j-1)*6;
     V center{x,y,39.-j*5};
     Path oval;
     for(int i=0;i<14;i++){
       double t=2*PI*i/14.;
       oval.push_back(center+V(24*cos(t)-18*sin(t),40*sin(t),20*sin(t)));
     }
     piece(Foot,center,24,oval);
   }
   piece(Chest,{650,922,-52},222,{{404,906,-88},{449,807,-70},{566,733,-38},{692,692,-24},{822,726,-70},{884,793,-37},{903,914,-38},{830,1053,-59},{702,1113,-34},{588,1125,-60},{475,1083,-48},{413,1023,-52}});
   piece(Neckerchief,{675,778,-74},206,{{446,763,-91},{544,719,-77},{729,677,-60},{882,719,-73},{847,784,-59},{716,813,-84},{498,814,-77}});
   piece(Feather,{449,885,12},80,{{310,935,-15},{370,810,4},{465,757,13},{577,788,22},{533,897,5},{435,981,8},{359,990,19}},-1,1);
   piece(Feather,{906,769,-14},77,{{773,773,2},{859,715,41},{976,673,-12},{1021,715,-22},{977,854,-17},{888,878,9},{807,837,-44}},1,1);
   piece(Feather,{420,921,-67},36,{{328,942,-64},{370,863,-55},{502,797,-42},{554,822,-64},{523,926,-43},{422,997,-57},{351,989,-69}},-1,2);
   piece(Feather,{381,902,-8},48,{{238,926,-51},{312,852,-13},{472,793,14},{581,802,-25},{518,893,-7},{406,965,-15},{308,994,-26},{253,975,-61}},-1,1);
   piece(Feather,{364,857,51},54,{{167,907,-18},{218,855,5},{312,813,60},{455,790,52},{569,801,-10},{524,838,33},{444,879,61},{310,923,43},{218,928,15}},-1,0);
   piece(Feather,{938,820,-61},48,{{838,778,-70},{931,702,-61},{1040,712,-82},{1041,789,-31},{980,873,-47},{899,897,-26},{853,850,-51}},1,3);
   piece(Feather,{994,788,1},43,{{862,768,-8},{971,689,17},{1095,678,-39},{1080,791,-2},{1039,840,16},{992,864,3},{921,829,-6}},1,2);
   piece(Feather,{1016,709,68},42,{{879,764,22},{943,691,64},{1085,598,78},{1129,669,26},{1104,753,68},{1032,789,86},{963,788,79}},1,1);
   piece(Feather,{1035,688,111},49,{{873,790,63},{930,713,91},{1001,636,130},{1091,579,127},{1135,591,80},{1131,647,95},{1051,713,119},{960,757,109}},1,0);
   piece(Neckerchief,{738,837,191},30,{{558,793,131},{679,752,165},{889,736,77},{839,816,141},{748,956,199},{710,922,205}});
   piece(Neckerchief,{733,813,224},24,{{554,801,155},{715,765,187},{891,730,118},{836,795,195},{735,867,232},{630,837,208}});
   piece(Head,{655,536,18},328,{{252,558,0},{272,469,2},{320,384,0},{396,311,0},{513,250,0},{646,218,-11},{786,237,-10},{895,285,-5},{973,363,0},{1020,447,0},{1038,535,0},{1023,617,0},{971,687,0},{893,738,4},{775,776,13},{610,802,20},{467,801,5},{370,776,-6},{302,714,0},{265,643,7}});
   piece(Crest,{886,172,62},41,{{638,333,104},{743,224,41},{866,149,-55},{960,81,-111},{1127,16,-257},{1081,104,-195},{1002,180,-138},{925,218,-28},{830,257,82},{737,291,120}});
   piece(Crest,{736,232,169},33,{{367,337,91},{471,267,106},{597,207,83},{762,147,18},{898,116,-66},{827,201,69},{731,297,168},{641,402,303},{622,396,296},{562,363,258}});
   piece(Beak,{715,606,337},39,{{659,607,336},{698,572,347},{759,577,321},{748,627,325},{730,649,328},{699,643,329}});
   piece(Beak,{712,581,358},42,{{656,606,345},{673,579,350},{701,552,337},{724,553,343},{764,572,323},{756,584,341},{711,599,366}});
   for(int y=0;y<size1;y++)for(int x=0;x<size1;x++){
     V c;int count=0;
     for(int j=0;j<SS;j++)for(int i=0;i<SS;i++){
       int idx=(y*SS+j)*W+x*SS+i;
       if(depth[idx]>-1e8){c=c+light[idx];count++;}
     }
     if(!count)continue;
     auto val=[&](double x){return (unsigned char)clamp(round(x/count),0.,255.);};
     atlas[(frame/cols*size1+y)*width+frame%cols*size1+x]={val(c.x),val(c.y),val(c.z),(unsigned char)round(255.*count/(SS*SS))};
   }
 }
};
int main(int argc,char** argv){
 flight=argc>2; if(argc<2){puts("Pass Tiantian.png path");return 1;}
 png_image img{};img.version=PNG_IMAGE_VERSION;
 if(!png_image_begin_read_from_file(&img,argv[1]))return 2;
 img.format=PNG_FORMAT_RGBA;sw=img.width;sh=img.height;
 if(sw!=1254||sh!=1254){fprintf(stderr,"Expected a 1254 x 1254 source image.\n");return 4;}
 original.resize(sw*sh);
 if(!png_image_finish_read(&img,nullptr,original.data(),0,nullptr))return 3;
 atomic<int> frame(0);vector<thread> threads;
 for(int i=0;i<5;i++)threads.emplace_back([&]{
    while(true){int f=frame++;if(f>=(flight?24:frames))break;Renderer(f).draw();}
 });
 for(auto& th:threads)th.join();
 int border=192;
 for(int j=0;j<height;j++)for(int i=0;i<width;i++){
   auto a=atlas[j*width+i];
   if(a.a>0)border=min({border,j%size1,i%size1,191-j%size1,191-i%size1});
 }
 fprintf(stderr,"Minimum margin: %d px\n",border);
 for(int f=0;f<frames;f++){
   int l=192,r=192,t=192,b=192;
   for(int j=0;j<192;j++)for(int i=0;i<192;i++){
    if(!atlas[(j+f/6*192)*width+i+f%6*192].a)continue;
    l=min(l,i);r=min(r,191-i);t=min(t,j);b=min(b,191-j);
   }
   if(min({l,r,t,b})<20||f==0)fprintf(stderr,"frame %d: %d,%d,%d,%d\n",f,l,r,t,b);
 }
 if(border<20){fprintf(stderr,"Unsafe cell margin.\n");return 5;}
 save(flight?"TiantianFlight.png":"TiantianSpin.png",atlas,width,flight?size1*4:height);
 for(int j=0;j<height;j++)for(int i=0;i<width;i++){
   auto &p=atlas[j*width+i]; V c(p.r,p.g,p.b);
   c=mix((j/size1)%2?V(21,27,40):V(247,249,253),c,p.a/255.);
   p={(unsigned char)c.x,(unsigned char)c.y,(unsigned char)c.z,255};
 }
 save(flight?"FlightPreview.png":"Preview.png",atlas,width,flight?size1*4:height);
}
CPP
"$scratch/render" "$src"
"$scratch/render" "$src" fly
