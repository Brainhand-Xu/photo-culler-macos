"""Package the arm64 python.org runtime, standard library and Pillow only."""
from pathlib import Path
from importlib.metadata import distribution
import shutil, subprocess, sys, sysconfig, os
import PIL

def run(*args):
    subprocess.run(args, check=True)

contents = Path(sys.argv[1]).resolve()
resources = contents / 'Resources'
frameworks = contents / 'Frameworks'
frameworks.mkdir(exist_ok=True)
stdlib = Path(sysconfig.get_path('stdlib'))
root = Path(sys.base_prefix)
lib = root / 'Python'
if not lib.is_file() or sys.version_info[:2] != (3,11):
    sys.exit('需要 python.org 的 Python 3.11 universal2')
target = resources / 'runtime' / 'lib' / stdlib.name
skip = {'site-packages','__pycache__','idlelib','test','tests','tkinter',
        'ensurepip','turtledemo','venv','lib2to3','distutils','pydoc_data'}
for parent, dest in [(stdlib,target), (Path(PIL.__file__).parent,target/'PIL')]:
    for directory, subs, files in os.walk(parent):
        subs[:] = [s for s in subs if s not in skip and not s.startswith('config-')]
        folder = dest / Path(directory).relative_to(parent)
        for name in files:
            if not name.endswith(('.py','.so','.dylib')): continue
            if name.startswith(('_tkinter','_imagingtk','_ssl.','_hashlib.','_curses','readline.')): continue
            src = Path(directory)/name
            folder.mkdir(parents=True,exist_ok=True)
            if name.endswith('.py'):
                shutil.copyfile(src,folder/name)
            else:
                run('lipo',src,'-extract','arm64','-output',folder/name) if 'x86_64' in subprocess.check_output(['lipo','-archs',src],text=True) else shutil.copyfile(src,folder/name)
                (folder/name).chmod(0o755)
shutil.copyfile(stdlib/'LICENSE.txt',resources/'Python-LICENSE.txt')
shutil.copyfile(next(Path(distribution('Pillow').locate_file(f)) for f in distribution('Pillow').files if str(f).endswith('licenses/LICENSE')),resources/'Pillow-LICENSE.txt')
dylib = frameworks/'libpython3.11.dylib'
run('lipo',lib,'-thin','arm64','-output',dylib)
dylib.chmod(0o755)
run('install_name_tool','-id','@executable_path/../Frameworks/'+dylib.name,dylib)
run('clang','-O2','-arch','arm64','-mmacosx-version-min=26.0','-I'+sysconfig.get_path('include'),'tools/service.c',dylib,'-o',contents/'MacOS/PhotoService')
for binary in [dylib, *target.rglob('*.so'), *target.rglob('*.dylib')]:
    imports = subprocess.check_output(['otool','-L',binary],text=True).splitlines()[1:]
    for line in (imports[1:] if binary.suffix == '.dylib' else imports):
        dep = line.strip().split(' (')[0]
        if not dep.startswith(('/System/','/usr/lib/','@')):
            sys.exit(f'依赖未封装 {binary.name}: {dep}')
    run('codesign','--force','--sign','-',binary)
