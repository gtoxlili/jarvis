// A family of twisted closed strings surrounds an open pupil. Frequencies
// travel in from opposite sides; the fine outer rings are the fixed scale.
struct Frame {
  left: array<vec4f, 4>,
  right: array<vec4f, 4>,
  film: vec4f,  // px, px, px per point, time
  view: vec4f,  // tilt, nod, aperture, search
}
@group(0) @binding(0) var<uniform> f: Frame;
const tau = 6.283185307;
fn turn(p: vec2f, a: f32) -> vec2f {
  let cs = cos(a); let sn = sin(a);
  return vec2f(p.x*cs-p.y*sn, p.x*sn+p.y*cs);
}
fn hash(v: f32) -> f32 {
  var q = fract(vec3f(v)*vec3f(.1031,.1030,.0973));
  q += dot(q,q.yzx+33.33);
  return fract((q.x+q.y)*q.z);
}
fn band(n: u32, side: f32) -> f32 {
  return mix(f.left[n/4u][n%4u],f.right[n/4u][n%4u],side);
}
fn pitch(u: f32, side: f32) -> f32 {
  let hz = clamp(u,0.,1.) * 13.99;
  let n = u32(hz)+1u;
  return mix(band(n,side),band(n+1u,side),smoothstep(0.,1.,fract(hz)));
}
fn project(p: vec2f) -> vec4f {
  return vec4f(p * vec2f(2.,-2.) * f.film.z / f.film.xy, 0., 1.);
}
fn color(x: f32) -> vec3f {
  let reply = smoothstep(-.2,.45,x);
  let me = vec3f(.38,.92,1.);
  let back = mix(vec3f(.69,.795,1.),vec3f(1.,.749,.48),clamp(f.right[0].x*2.5+f.view.w*.46,0.,1.));
  return mix(me, back, reply);
}
fn surface(a: f32, lane: f32) -> vec3f {
  let t = f.film.w;
  let opening = f.view.z;
  let c = cos(a); let s = sin(a);
  let side = smoothstep(-.28,.28,c);
  let breath = band(0u,side);
  let tone = pitch((s+1.)*.5,side);
  let theta = a*2. + lane*tau + .52*sin(a*3.-t*.51) + t*.385;
  let flute = 1. + .23*cos(a*3.+lane*2.-t*.44) + .34*tone;
  let crest = (19.+breath*8.)*flute;
  let rad = 63.+crest*cos(theta)+4.5*sin(a*3.+t*.57)+tone*12.;
  let depth = (crest+12.)*sin(theta) + 15.*sin(a*2.-.22*t);
  let yz = turn(vec2f(s*rad,depth),.64 + .14*cos(t*.37)+f.view.y*.37);
  let xz = turn(vec2f(c*rad,yz.y),-.24+f.view.x*.41+.09*sin(t*.29));
  let spread = pow(1.-opening,2.);
  let pos = turn(vec2f(xz.x,yz.x)*318./(333.-xz.y),-.49+.1*sin(t*.19) + spread*(lane*2.-1.));
  return vec3f(pos*vec2f(1.+.68*spread,1.-.94*spread),xz.y);
}
fn string(u: f32, i: u32) -> vec3f {
  let t = f.film.w;
  let a = u*tau;
  if (i<64u) {return surface(a,f32(i)/64.);}
  if (i<86u) {
    let lane = f32(i-64u)/21.;
    let x = u*2.-1.; let d=abs(x);
    let source = smoothstep(-.07,.07,x);
    let b = band(0u,source);
    let envelope = pow(max(0.,sin(d*3.14159)),1.4);
    let energy = (7.+b*32.+pitch(d,source)*34.)*envelope;
    let phase = 12.*d + t*(1.14+source*.4) + lane*3.1 + source*2.;
    let y = energy*(.7*sin(phase)+.31*sin(phase*1.88+lane*2.)) + (lane-.5)*envelope*6.;
    return vec3f(x*211.,y,40.*cos(phase));
  }
  let j = f32(i-86u);
  var pos = vec2f(cos(a),sin(a))*(96.+j*2.25);
  if (i>=89u) {
    let orbit = j-3.;
    let angle = -.28+orbit*.275+f.view.x*.16;
    pos = turn(vec2f((135.-orbit*7.)*cos(a),(31.+orbit*14.+f.view.y*8.)*sin(a)),angle);
  }
  return vec3f(pos*f.view.z,0.);
}
struct Vertex {
  @builtin(position) p: vec4f,
  @location(0) uv: vec2f,
  @location(1) light: vec4f,
  @location(2) mode: f32,
}
@vertex fn filament(@builtin(vertex_index) v: u32,@builtin(instance_index) i: u32) -> Vertex {
  let u = f32(v/2u)/224.;
  let p = string(u,i);
  let next = string(u+1./224.,i);
  let normal = normalize(vec2f(p.y-next.y,next.x-p.x)+vec2f(.00001));
  let side = f32(v%2u)*2.-1.;
  let face = smoothstep(-53.,64.,p.z);
  let key = i%11u==0u;
  var width = select(.65,1.05,key);
  var a = (.085+.275*face)*select(1.,1.82,key);
  var white = .32+face*.45;
  if (i>=64u && i<86u) {
    let gate = smoothstep(10.,33.,abs(p.x))*(1.-smoothstep(129.,204.,abs(p.x)));
    a = (.10+.11*face)*gate;
    white = .26+face*.48;
    if (i==74u) { a = gate*.95; width = 1.2; white = .92; }
  } else if (i>=86u) {
    a = select(.17,.42,i==86u || i==90u);
    if (i==87u || i==89u || i==91u) { a *= .45+.55*cos(u*tau*98.); }
    white = .54;
  }
  let c = mix(color(p.x/75.),vec3f(1.),white);
  return Vertex(project(p.xy+normal*side*width),vec2f(side,0.),vec4f(c,a),0.);
}
@vertex fn spark(@builtin(vertex_index) v: u32,@builtin(instance_index) index: u32) -> Vertex {
  let corner = vec2f(f32(v&1u),f32(v>>1u))*2.-1.;
  let t = f.film.w;
  let id = f32(index);
  let r = hash(id+83.2); let q = hash(id+9.7);
  var p = vec2f(0.); var offset = corner;
  var mode = 1.; var a = 1.; var white = .5;
  if (index<2400u) {
    let theta = tau * r + (t*.078) * (q-.52);
    let s = surface(theta,q);
    let scatter = pow(hash(id+78.),5.)*31.+.45;
    p = s.xy + vec2f(cos(theta),sin(theta))*scatter;
    let close = smoothstep(-58.,67.,s.z);
    offset *= .61+close*.88+pow(hash(id*.94),7.)*1.4;
    a = (.25+.75*close)*(.7+.3*sin(t*1.4+q*48.));
  } else if (index<2580u) {
    let n = index-2400u;
    let major = n % 15u == 0u;
    let theta = f32(n)*tau/180.;
    let len = select(1.06,3.1,major);
    p = turn(vec2f(103.+len,0.),theta);
    offset = turn(corner*vec2f(len,.43),theta);
    mode = 2.; a = select(.26,.74,major);
  } else if (index<2592u) {
    let j = index-2580u;
    let i = 89u + j%4u;
    let speed = .026 + r*.019 + f.view.w*.11;
    p = string(fract(q+t*speed),i).xy;
    offset *= select(5.,10.,j%3u==0u);
    mode = 3.; white=.92;
  } else {
    let n = index-2592u;
    let side = f32(n%2u);
    let away = side*2.-1.;
    let travel = fract(t*.3 + f32(n/2u)*.2);
    let x = mix(1.-travel,travel,side)*182.;
    p = vec2f(away*x,0.);
    offset *= vec2f(31.,4.);
    mode = 3.; a = band(0u,side)*1.5*smoothstep(14.,42.,x);
  }
  let c = mix(color(p.x/78.),vec3f(1.),white);
  return Vertex(project(p+offset),corner,vec4f(c,a*f.view.z),mode);
}
@fragment fn expose(v:Vertex) -> @location(0) vec4f {
  let d = abs(v.uv);
  var k = 1.-smoothstep(.04,1.,d.x);
  if (v.mode > .5) { k=1.-smoothstep(.08,1.,length(d)); }
  if (v.mode > 1.5) { k = (1.-smoothstep(.26,1.,d.y)); }
  if (v.mode > 2.5) {
    k = .48*exp(-length(d)*4.) + exp(-length(d)*10.) + .64*exp(-min(d.x,d.y)*37.-max(d.x,d.y)*2.3);
  }
  let a = min(1.,k*v.light.a);
  return vec4f(v.light.rgb*a,a);
}
