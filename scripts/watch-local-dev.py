"""Run with python3 scripts/watch-local-dev.py on the 1.4 branch. Ctrl-C stops watching."""
from pathlib import Path
import fcntl, os, plistlib, subprocess, time, tempfile
root = Path(__file__).resolve().parents[1]
home = Path.home()
cache = home / 'Library/Caches/MocawaveDev14'
name = 'Mocawave 1.4.app'
app = home / 'Applications' / name
bundle = 'wave.mocawave.app.alpha14'
data = home / 'Library/Containers' / bundle / 'Data/Library/Application Support/mocawave'
request = data / 'dev-reload'
built = cache / 'DerivedData/Build/Products/Debug' / name
register = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
def run(*args):
    subprocess.run(args, cwd=root, check=True)
def active():
    return subprocess.run(['pgrep','-f','^'+str(app / 'Contents/MacOS/Mocawave 1.4')+'( |$)'],stdout=subprocess.DEVNULL).returncode == 0
def signature():
    files = [root/'App-Info.plist',root/'Config/Mocawave.dev.entitlements',root/'Mocawave.xcodeproj/project.pbxproj']
    files.extend(p for p in (root/'Mocawave').rglob('*') if p.suffix in {'.swift','.png','.json','.xcassets','.metal','.strings'})
    return sorted((str(f),f.stat().st_mtime_ns,f.stat().st_size) for f in files if f.is_file())
def check_branch():
    if subprocess.check_output(['git','branch','--show-current'],cwd=root,text=True).strip() != 'codex/mocawave-1.4':
        raise SystemExit('Leaving the 1.4 branch. Watch stopped.')
def deploy():
    check_branch()
    for path in (built, app):
        if path.is_symlink() or plistlib.loads((path/'Contents/Info.plist').read_bytes())['CFBundleIdentifier'] != bundle:
            raise SystemExit('Unexpected app identifier or symlink.')
    with tempfile.TemporaryDirectory(dir=cache) as temp:
        new = Path(temp)/'next.app'
        run('ditto',built,new)
        run('codesign','--verify','--strict',new)
        reopen = active()
        if reopen:
            print('Ready. Waiting for paused playback.',flush=True)
            request.touch()
            try:
                while active():
                    time.sleep(0.3)
            finally:
                request.unlink(missing_ok=True)
        check_branch()
        old = Path(temp)/'previous.backup'
        app.rename(old)
        try:
            new.rename(app)
        except BaseException:
            old.rename(app)
            raise
        if reopen:
            run('open','-a',app,'--args','--resume-preview')
        subprocess.run([register,'-u',built],stdout=subprocess.DEVNULL)
        run(register,'-f',app)
        print('Installed Debug',time.ctime(),flush=True)
if __name__ == '__main__':
    cache.mkdir(parents=True,exist_ok=True)
    lock = (cache/'watch.lock').open('w')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    lock.write(str(os.getpid()))
    lock.flush()
    check_branch()
    last=signature()
    print('Watching',root,flush=True)
    while True:
        time.sleep(1)
        check_branch()
        current=signature()
        if current == last: continue
        time.sleep(1)
        if current != signature(): continue
        last=current
        try:
            run('/bin/zsh',root/'scripts/build-local-dev.zsh')
            if current == signature(): deploy()
        except (OSError,subprocess.CalledProcessError) as error:
            print('Build or install failed:',error,flush=True)
