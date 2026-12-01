#!/usr/bin/env python3
"""Private native AppleEvent / dispatch quit and process lease, no visible windows or real app."""
import json,os,pathlib,plistlib,shutil,subprocess,tempfile,time,uuid,concurrent.futures
repo=pathlib.Path(__file__).resolve().parents[1]
subprocess.run(['swift','build','--disable-keychain','--target','MacOSXCore'],cwd=repo,check=True,stdout=subprocess.DEVNULL)
binary=pathlib.Path(subprocess.check_output(['swift','build','--disable-keychain','--show-bin-path'],cwd=repo,text=True).strip())
with tempfile.TemporaryDirectory(prefix='macos-x-application-lifecycle-') as tmp:
 root=pathlib.Path(tmp);app=root/'Fixture.app';contents=app/'Contents';(contents/'MacOS').mkdir(parents=True)
 identifier='cc.anjing.lifecycle.fixture.'+uuid.uuid4().hex
 (contents/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier,CFBundleExecutable='Fixture',CFBundleName='Private Lifecycle Fixture',CFBundlePackageType='APPL',CFBundleVersion='1',LSUIElement=True)))
 exe=contents/'MacOS/Fixture'
 subprocess.run(['xcrun','swiftc','-parse-as-library','-I',str(binary/'Modules'),*map(str,(binary/'MacOSXCore.build').glob('*.swift.o')),str(repo/'Sources/MacOSX/Shared/ApplicationLifecycle.swift'),str(repo/'tools/application-lifecycle-regression.swift'),'-o',str(exe)],check=True)
 subprocess.run(['codesign','--force','--sign','-',str(app)],check=True,stderr=subprocess.DEVNULL)
 children=[]
 def start(mode,case,report):
  log=(root/(report.name+'.log')).open('w');p=subprocess.Popen([str(exe),mode,str(case),str(report)],stdout=log,stderr=log);children.append(p);log.close();return p
 def wait_report(report,phase):
  for _ in range(160):
   if report.exists():
    try:
     d=json.loads(report.read_text())
     if d['phase']==phase:return d
    except (ValueError,KeyError):pass
   time.sleep(.025)
  raise AssertionError('No '+phase+' report: '+str(report))
 def quit(p):subprocess.run([str(exe),'--quit',str(p.pid)],check=True,timeout=3,stdout=subprocess.DEVNULL)
 try:
  for mode in ['dispatch','appleevent','refuse']:
   report=root/(mode+'.json');p=start(mode,root/mode,report)
   if mode!='dispatch':
    wait_report(report,'ready');quit(p)
    if mode=='refuse':wait_report(report,'refused');assert p.poll() is None;quit(p)
    else:quit(p)
   try:p.wait(timeout=5)
   except subprocess.TimeoutExpired:
    print('PRIVATE REPORT',report.read_text() if report.exists() else 'missing',flush=True)
    print((root/(report.name+'.log')).read_text(errors='replace'),flush=True)
    subprocess.run(['sample',str(p.pid),'1','1','-file',str(root/'sample.txt')],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    print((root/'sample.txt').read_text(errors='replace')[:9000],flush=True)
    raise
   assert p.returncode==0
   d=json.loads(report.read_text());assert d['phase']=='complete' and d['cleanups']==1 and d['windows']==0,d
   assert d['seconds']>=.25 and d['seconds']<5,d
   print('PASS native lifecycle:',mode,'async cleanup, no input events, no windows',flush=True)
  report=root/'primary.json';case=root/'lease';p=start('primary',case,report);wait_report(report,'ready')
  others=json.loads(subprocess.check_output([str(exe),'--probe-others'],text=True));assert others==[p.pid],others
  unsafe=root/'unsafe';unsafe.mkdir();sentinel=root/'sentinel';sentinel.write_text('untouched');(unsafe/'instance.lock').symlink_to(sentinel)
  subprocess.run([str(exe),'--reject-lease',str(unsafe)],check=True,timeout=3);assert sentinel.read_text()=='untouched'
  def duplicate(n):
   dest=root/('duplicate-'+str(n)+'.txt');q=start('duplicate',case,dest);q.wait(timeout=5);assert q.returncode==0 and dest.read_text()=='secondary'
  with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:list(pool.map(duplicate,range(8)))
  time.sleep(.15);d=json.loads(report.read_text());assert d['reopens']>=1 and d['cleanups']==0 and p.poll() is None,d
  # This signal targets only our private child. OS releases the lease after crash.
  p.kill();p.wait(timeout=3)
  report2=root/'recovered.json';p=start('primary',case,report2);wait_report(report2,'ready');quit(p);p.wait(timeout=5);assert p.returncode==0
  print('PASS atomic lease: concurrent duplicate launches forwarded, primary kept, crash recovery; private identity only',flush=True)
  # Compile the real product Main too, replacing only modules/UI with a stub.
  entry=root/'Entry.app';ec=entry/'Contents';(ec/'MacOS').mkdir(parents=True)
  entry_id=identifier+'.entry'
  (ec/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=entry_id,CFBundleExecutable='Entry',CFBundleName='Private Entry Fixture',CFBundlePackageType='APPL',CFBundleVersion='1',LSUIElement=True)))
  stub=root/'EntryDelegate.swift'
  stub.write_text("""import AppKit
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let termination = ApplicationTermination()
    func applicationDidFinishLaunching(_ note: Notification) {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PRIVATE_ENTRY_REPORT"]!)
        try! Data("started".utf8).write(to: root.appendingPathComponent(String(getpid())+".started"))
    }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        termination.request(app, prepare: { $0(true) }, cleanup: { $0() })
    }
}
""")
  entry_exe=ec/'MacOS/Entry'
  subprocess.run(['xcrun','swiftc','-parse-as-library','-I',str(binary/'Modules'),*map(str,(binary/'MacOSXCore.build').glob('*.swift.o')),str(repo/'Sources/MacOSX/Shared/ApplicationLifecycle.swift'),str(repo/'Sources/MacOSX/Main.swift'),str(stub),'-o',str(entry_exe)],check=True)
  subprocess.run(['codesign','--force','--sign','-',str(entry)],check=True,stderr=subprocess.DEVNULL)
  entry_reports=root/'entry-reports';entry_reports.mkdir()
  env=dict(os.environ,PRIVATE_ENTRY_REPORT=str(entry_reports))
  entrants=[]
  for _ in range(8):
   q=subprocess.Popen([str(entry_exe)],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);children.append(q);entrants.append(q)
  for _ in range(120):
   if len([q for q in entrants if q.poll() is None])==1 and len(list(entry_reports.glob('*.started')))==1:break
   time.sleep(.025)
  else:raise AssertionError('Real Main did not keep exactly one primary')
  live=[q for q in entrants if q.poll() is None][0]
  assert len(list(entry_reports.glob('*.started')))==1
  quit(live);live.wait(timeout=5);assert live.returncode==0
  print('PASS real product entry: eight cold concurrent launches construct one delegate; native quit completes',flush=True)

 finally:
  for p in children:
   if p.poll() is None:p.kill();p.wait(timeout=3)
