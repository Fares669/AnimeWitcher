"""Actual release-mode GUI browsing on the same Linux virtual display.
No injected app fixtures or account login; screenshots plus process CPU/PSS.
"""
import argparse
import json
import os
import pathlib
import re
import statistics
import subprocess
import threading
import time
import unicodedata
import psutil
from PIL import Image

def command(*args, check=True, timeout=15):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          check=check, timeout=timeout, text=True).stdout.strip()

def snapshot(path):
    command("import", "-window", "root", str(path), timeout=30)
    return path

def norm(s):
    s = ''.join(c for c in unicodedata.normalize('NFKD', s) if not unicodedata.combining(c))
    return s.replace('ـ','').replace('أ','ا').replace('إ','ا').replace('آ','ا').lower()

def words(path):
    out=command("tesseract",str(path),"stdout","-l","ara+eng","--psm","11","tsv",check=False,timeout=30)
    result=[]
    for line in out.splitlines()[1:]:
        p=line.split("\t",11)
        if len(p)==12 and p[11].strip():
            try:
                result.append((norm(p[11].strip()),int(p[6]),int(p[7]),int(p[8]),int(p[9]),float(p[10])))
            except ValueError:
                pass
    return result

def click(x,y):
    command("xdotool","mousemove",str(int(x)),str(int(y)),"click","1")

def choose_text(path, options):
    rows=words(path)
    # Prefer lower footer for onboarding buttons, exact token to avoid other controls.
    for option in options:
        n=norm(option)
        matches=[r for r in rows if r[0] == n]
        if matches:
            text,x,y,w,h,conf=max(matches,key=lambda r:(r[2],r[5]))
            click(x+w/2,y+h/2)
            return text
    return None

def pixels(path):
    im=Image.open(path).convert("RGB")
    return im.getextrema(), len(im.resize((96,60)).getcolors(5760) or [])

def wait_window(proc, directory):
    last=''
    activated=set()
    deadline=time.monotonic()+120
    attempt=0
    while time.monotonic()<deadline:
        if proc.poll() is not None:
            raise RuntimeError("app exited before window")
        mapped=command("wmctrl","-lpG",check=False)
        for line in mapped.splitlines():
            fields=line.split(None,8)
            if len(fields)<9:continue
            try:
                if int(fields[2])!=proc.pid or fields[8]!="AnimeWitcher" or int(fields[5])<700 or int(fields[6])<500:continue
            except ValueError:
                continue
            wid=fields[0]
            info=command("xwininfo","-id",wid,check=False)
            if "IsViewable" not in info:continue
            if wid not in activated:
                command("wmctrl","-ia",wid,check=False)
                activated.add(wid)
                time.sleep(3)
            # Keep the app's ordinary default size; resizing before its first
            # frame can make the Impeller embedder wait for a different size.
            active=command("xprop","-root","_NET_ACTIVE_WINDOW",check=False)
            path=snapshot(directory/"window-check.png")
            colors,count=pixels(path)
            last=str((colors,count,active))
            # Avoid ImageMagick single-window capture: both binaries stalled on it.
            # Root shots are the visible user's actual view. Independently sample
            # XGetImage via xwd if they are blank.
            if count>15 and any(hi>lo for lo,hi in colors):
                print("LINUX_AB_WINDOW "+json.dumps({"pid":proc.pid,"window":wid,"dimensions":fields[5:7],"color_samples":count,"active":active}),flush=True)
                return wid
            if attempt%5==0:
                try:
                    with open(directory/"xwd-root.xwd","wb") as out:
                        subprocess.run(["xwd","-root","-silent"],stdout=out,stderr=subprocess.DEVNULL,check=False,timeout=8)
                    command("convert",str(directory/"xwd-root.xwd"),str(directory/"xwd-root.png"),check=False,timeout=8)
                    if (directory/"xwd-root.png").exists():
                        print("LINUX_AB_XWD_PIXELS "+json.dumps(pixels(directory/"xwd-root.png")),flush=True)
                except (subprocess.TimeoutExpired,OSError,ValueError):
                    print("LINUX_AB_XWD_UNAVAILABLE",flush=True)
                finally:
                    (directory/"xwd-root.xwd").unlink(missing_ok=True)
            break
        if attempt%5==0:
            print("LINUX_AB_WAIT "+json.dumps({"attempt":attempt,"wmctrl":mapped,"last_pixels":last}),flush=True)
        attempt+=1
        time.sleep(2)
    print("LINUX_AB_XTREE "+command("xwininfo","-root","-tree",check=False)[:1600],flush=True)
    raise RuntimeError("no actual nonblack AnimeWitcher window frames")

def safe_native_diagnostics(path):
    # Category counts only; never publish arbitrary log contents.
    log=path.read_text(errors="replace").lower()
    categories={
        "impeller_opengles": r"using the impeller rendering backend \(opengles",
        "impeller_vulkan": r"using the impeller rendering backend \(vulkan",
        "gl_frame_size_timeout": r"timed out waiting for opengl frame of size",
        "alsa_mixer_missing": r"can.t attach card to mixer",
        "egl_failure": r"egl_bad|failed to create egl",
        "unhandled_exception": r"unhandled exception",
        "fatal": r"fatal error|segmentation fault",
    }
    print("LINUX_AB_NATIVE_DIAGNOSTICS "+json.dumps({k:len(re.findall(v,log)) for k,v in categories.items()}),flush=True)

def process_stats(proc):
    try:
        p=psutil.Process(proc.pid)
        objects=[p]+p.children(recursive=True)
        cpu=0.0; rss=0; pss=0; ok=True
        for obj in objects:
            try:
                ct=obj.cpu_times();cpu+=ct.user+ct.system
                m=obj.memory_full_info();rss+=m.rss
                if hasattr(m,'pss'):pss+=m.pss
                else:ok=False
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
        return (time.monotonic(),cpu,rss,pss if ok else None)
    except psutil.Error:
        return None

def stage(proc,label,action):
    samples=[]
    stop=threading.Event()
    def collect():
        while not stop.is_set():
            s=process_stats(proc)
            if s is not None:samples.append(s)
            stop.wait(.5)
    thread=threading.Thread(target=collect,daemon=True)
    thread.start()
    try: action()
    finally: stop.set();thread.join()
    end=process_stats(proc)
    if end is not None:samples.append(end)
    if len(samples)<2: raise RuntimeError("not enough live samples: "+label)
    elapsed=samples[-1][0]-samples[0][0]
    cpu=samples[-1][1]-samples[0][1]
    result={'stage':label,'seconds':round(elapsed,2),'cpu_seconds':round(cpu,3),
            'cpu_pct_one_core':round(100*cpu/elapsed,2),
            'rss_peak_mib':round(max(s[2] for s in samples)/1048576,2),
            'rss_median_mib':round(statistics.median(s[2] for s in samples)/1048576,2),
            'pss_peak_mib':round(max(s[3] for s in samples)/1048576,2) if all(s[3] is not None for s in samples) else None,
            'pss_median_mib':round(statistics.median(s[3] for s in samples)/1048576,2) if all(s[3] is not None for s in samples) else None}
    print("LINUX_AB_STAGE "+json.dumps(result),flush=True)
    return result

def scroll(direction,count=12):
    command("xdotool","mousemove","650","450")
    button="5" if direction=="down" else "4"
    for _ in range(count):
        command("xdotool","click","--repeat","2","--delay","60",button)
        time.sleep(.55)

def get_ocr(path):
    return ' '.join(r[0] for r in words(path))[:1000]

def launch(exe,profile,log):
    profile.mkdir(parents=True,exist_ok=True)
    env=os.environ.copy()
    env.update(HOME=str(profile),XDG_CONFIG_HOME=str(profile/"config"),
               XDG_DATA_HOME=str(profile/"data"),XDG_CACHE_HOME=str(profile/"cache"),
               XDG_STATE_HOME=str(profile/"state"),XDG_RUNTIME_DIR=str(profile/"runtime"),LIBGL_ALWAYS_SOFTWARE="1",GDK_BACKEND="x11",GDK_SCALE="1",GDK_DPI_SCALE="1",NO_AT_BRIDGE="1")
    for directory in ('config','data','cache','state','runtime'):(profile/directory).mkdir(mode=0o700,exist_ok=True)
    return subprocess.Popen([str(exe)],cwd=str(exe.parent),env=env,stdout=log,stderr=subprocess.STDOUT)

def run(exe,label,profile,output,initialize,passnum):
    directory=output/f"{label}-{passnum}"
    directory.mkdir(parents=True,exist_ok=True)
    info={'label':label,'pass':passnum,'stages':[],'status':'started'}
    logpath=output.parent/f"{label}-{passnum}.private.log"
    with open(logpath,'wb') as log:
        proc=launch(exe,profile,log)
        try:
            wid=wait_window(proc,directory)
            time.sleep(8)
            if initialize:
                for n in range(7):
                    path=snapshot(directory/f"onboard-{n}.png")
                    ocr=get_ocr(path)
                    # Only traverse the real setup flow, not generic watch actions.
                    tapped=choose_text(path,['التالي','Next'])
                    if not tapped and ('ابدا المشاهده' in ocr or 'ابدا المشاهدة' in ocr or 'start watching' in ocr):
                        tapped=choose_text(path,['ابدأ','Start','المشاهدة','watching'])
                    if not tapped: break
                    print(f"LINUX_AB_ONBOARD {label} step {n+1}: clicked recognized navigation label",flush=True)
                    time.sleep(3)
            time.sleep(20 if initialize else 12)
            home=snapshot(directory/"home-before.png")
            ocr=get_ocr(home)
            info['home_ocr']=ocr
            print("LINUX_AB_HOME "+json.dumps({'label':label,'pass':passnum,'ocr':ocr},ensure_ascii=False),flush=True)
            # Do not claim successful catalogue if onboarding/error or no visible title/text.
            if any(x in ocr for x in ['التالي','next watching','ابدا المشاهدة','start watching']):
                info['status']='onboarding-visible'
                return info
            if len(ocr)<10:
                info['status']='no-readable-home'
                return info
            info['stages'].append(stage(proc,"home-idle",lambda:time.sleep(10)))
            info['stages'].append(stage(proc,"home-scroll-down",lambda:scroll("down")))
            snapshot(directory/"home-down.png")
            info['stages'].append(stage(proc,"home-scroll-up",lambda:scroll("up")))
            top=snapshot(directory/"home-return.png")
            # For normal browsing, use a recognized search label if available.
            # Do not click arbitrary account/video controls or assume success.
            clicked=choose_text(top,['بحث','Search','البحث'])
            if clicked:
                time.sleep(3)
                search=snapshot(directory/"search-open.png")
                info['search_ocr']=get_ocr(search)
                # The real visible search input may be an editable hint. Use
                # recognized text only, never account or playback controls.
                if choose_text(search,['بحث','Search','البحث','ابحث']):
                    command('xdotool','type','--clearmodifiers','Naruto')
                    command('xdotool','key','Return')
                    time.sleep(12)
                    results=snapshot(directory/'search-results.png')
                    info['results_ocr']=get_ocr(results)
                    if 'naruto' in info['results_ocr']:
                        info['stages'].append(stage(proc,'search-results-scroll',lambda:scroll('down',8)))
                        snapshot(directory/'search-down.png')
                    else:
                        info['search_note']='result title not confirmed'
                else:
                    info['search_note']='editable search hint not confirmed'
            else:
                info['search_ocr']='search label not recognized; did not guess'
            info['status']='browsed'
            return info
        except Exception as ex:
            info['status']='blocked: '+type(ex).__name__+': '+str(ex)
            print("LINUX_AB_BLOCKED "+json.dumps(info,ensure_ascii=False),flush=True)
            try:snapshot(directory/"blocked.png")
            except Exception:pass
            return info
        finally:
            proc.terminate()
            try:proc.wait(timeout=15)
            except subprocess.TimeoutExpired:
                proc.kill();proc.wait()
            time.sleep(2)
            log.flush()
            safe_native_diagnostics(logpath)
            (directory/"metrics.json").write_text(json.dumps(info,ensure_ascii=False,indent=2))

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--release',type=pathlib.Path,required=True)
    parser.add_argument('--candidate',type=pathlib.Path,required=True)
    parser.add_argument('--output',type=pathlib.Path,required=True)
    args=parser.parse_args()
    output=args.output.resolve(); output.mkdir(parents=True,exist_ok=True)
    command("xsetroot","-solid","#1a4bd3")
    time.sleep(1)
    canary=snapshot(output/"display-canary.png")
    extrema=Image.open(canary).convert("RGB").getextrema()
    print("LINUX_AB_DISPLAY_CANARY "+json.dumps({"extrema":extrema}),flush=True)
    if extrema==((0,0),(0,0),(0,0)):
        raise RuntimeError("virtual display screenshot canary was black")
    # Leave a blue desktop as an independent background witness.
    executables={'release':args.release.resolve(),'candidate':args.candidate.resolve()}
    results=[]
    for label,passnum in [('release',1),('candidate',1),('candidate',2),('release',2)]:
        results.append(run(executables[label],label,output.parent/f"profile-{label}",output,passnum==1,passnum))
        if len(results)==2 and all(r['status']!='browsed' for r in results):
            break
    (output/"summary.json").write_text(json.dumps(results,ensure_ascii=False,indent=2))
    print("LINUX_AB_SUMMARY "+json.dumps(results,ensure_ascii=False),flush=True)
