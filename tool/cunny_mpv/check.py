#!/usr/bin/env python3
"""Check executed libmpv stages *and* actual pixel changes at 2x.
No download, reference quality claim or GPU-speed measurement. Linux/EGL.
Usage: python3 tool/cunny_mpv/check.py [--binary /path/to/compiled/smoke]
Requires a software or hardware OpenGL 4.3+ context; see README.md.
"""
import argparse, pathlib, re, subprocess, tempfile
ROOT = pathlib.Path(__file__).resolve().parents[2]
SHADERS = ROOT / "assets/cunny/soft/float"

def fp32(text):
    # Equivalent to cunnyLegacyGlSource: the Flutter unit suite checks the
    # actual materialized files. Do not remove arbitrary preprocessor blocks.
    ext = "#extension GL_EXT_shader_explicit_arithmetic_types_float16 : enable\n"
    half = "#ifdef GL_EXT_shader_explicit_arithmetic_types_float16\n"
    half += "#\tdefine V4 f16vec4\n#\tdefine M4 f16mat4\n#\tdefine F float16_t\n"
    std = "#\tdefine V4 vec4\n#\tdefine M4 mat4\n#\tdefine F float"
    template = ext + half + "#else\n" + std + "\n#endif"
    if text.count(template) != text.count("//!COMPUTE "):
        raise ValueError("unrecognized upstream float hook")
    return text.replace(template, std)

def run(binary, directory, fixture, shader, name, size):
    ppm=directory / (name+".ppm")
    result=subprocess.run([binary,fixture,shader,*map(str,size),ppm],capture_output=True,timeout=40)
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace")[-2000:])
    print(result.stderr.decode().strip())
    stages=set(re.findall(r"pass 'user shader: (CuNNy-[\w-]+) \(luma\)': last [1-9]\d*us",result.stdout.decode()))
    data=ppm.read_bytes().split(b'\n',3)[-1]
    if len(set(data))<16: raise RuntimeError("empty/flat output")
    return stages,data

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary",type=pathlib.Path)
    args=parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        d=pathlib.Path(work)
        executable=args.binary
        if not executable:
            executable=d/"smoke"
            flags=subprocess.check_output(["pkg-config","--cflags","--libs","mpv","egl","gl"],text=True).split()
            subprocess.run(["cc","-Wall","-Wextra",ROOT/"tool/cunny_mpv/libmpv_smoke.c",*flags,"-o",executable],check=True)
        fixture=d/"still.mkv"
        subprocess.run(["ffmpeg","-v","error","-f","lavfi","-i","testsrc2=s=64x48:r=24","-vf","select=eq(n\\,0),loop=loop=-1:size=1:start=0,setpts=N/(24*TB)","-t","2","-c:v","ffv1","-pix_fmt","yuv420p",fixture],check=True,timeout=20)
        off,base=run(executable,d,fixture,"","off",(128,96))
        assert not off
        for source in sorted(SHADERS.glob("*.glsl")):
            text=source.read_text()
            shader=d/source.name
            shader.write_text(fp32(text))
            required=set(re.findall(r"^//!DESC ([\w-]+)",text,re.M))
            stages,output=run(executable,d,fixture,shader,source.stem,(128,96))
            if stages!=required or output==base: raise RuntimeError(source.name)
            print(f"{source.stem}: {len(stages)} timed stages; {sum(a!=b for a,b in zip(base,output))}/{len(base)} output bytes differ from Off")
        off1,pixels=run(executable,d,fixture,"","off1",(64,48))
        bypass,same=run(executable,d,fixture,shader,"bypass",(64,48))
        if off1 or bypass or pixels!=same: raise RuntimeError("1x bypass regression")
        print("1x bypass: no neural stages, RGB identical to Off")

if __name__=="__main__":
    main()
