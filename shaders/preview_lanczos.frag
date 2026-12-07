#include <flutter/runtime_effect.glsl>
// Single axis only, for the explicitly opened SDR still comparison.
// Sample at texel centers, never interpolate the model's own samples.
uniform vec2 sourceSize;
uniform vec2 targetSize;
uniform vec2 scale;
uniform float vertical;
uniform sampler2D source;
out vec4 fragColor;

float kernel(float x) {
  float a = abs(x) * 3.14159265;
  if (a < 0.0001) return 1.;
  return 3.*sin(a)*sin(a/3.)/(a*a);
}
vec4 texel(vec2 p) {
  return texture(source, (clamp(p,vec2(0.),sourceSize-1.)+.5)/sourceSize);
}
void main() {
  vec2 p = (FlutterFragCoord().xy - targetSize*.5)*scale + sourceSize*.5 - .5;
  vec2 axis = vertical > .5 ? vec2(0.,1.) : vec2(1.,0.);
  float v = dot(p,axis);
  float lower = floor(v);
  vec2 center = floor(p+.5)*(vec2(1.)-axis) + axis*lower;
  float spread = max(1.,dot(scale,axis));
  vec4 a = texel(center), b = texel(center+axis);
  vec4 sum=vec4(0.); float total=0.;
  // The host pre-reduces axes exceeding 8:1; bounded loops also compile on
  // GLES-class Flutter engines. Most preview draws need just six samples.
  for (int i = -23; i <= 24; ++i) {
    float x=(float(i)+lower-v)/spread;
    if (x >= 3.) break;
    if (x <= -3.) continue;
    float w=kernel(x);
    sum+=w*texel(center+float(i)*axis); total+=w;
  }
  vec4 r=sum/total;
  fragColor=mix(r,clamp(r,min(a,b),max(a,b)),.7);
}
