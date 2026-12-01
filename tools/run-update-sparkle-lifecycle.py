#!/usr/bin/env python3
"""Real signed private Sparkle preparation + cancel-on-quit; no installation or GUI."""
import functools, http.server, json, os, pathlib, plistlib, re, shutil, signal, subprocess, tempfile, threading, time, urllib.error, urllib.parse, urllib.request, uuid
repo = pathlib.Path(__file__).resolve().parents[1]
framework = repo/'.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64'
sign = repo/'.build/artifacts/sparkle/Sparkle/bin/sign_update'
subprocess.run(['swift','build','--disable-keychain','--target','MacOSXCore'],cwd=repo,check=True,stdout=subprocess.DEVNULL)
binary = pathlib.Path(subprocess.check_output(['swift','build','--disable-keychain','--show-bin-path'],cwd=repo,text=True).strip())
archive_requests = {}
class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*args): pass
    def send_head(self):
        path=urllib.parse.urlsplit(self.path).path
        if not re.fullmatch(r'/cc\.anjing\.sparkle-lifecycle\.fixture\.[0-9a-f]{32}/(?:appcast\.xml|update\.zip)',path):
            self.send_error(404);return None
        return super().send_head()
    def do_GET(self):
        path=urllib.parse.urlsplit(self.path).path
        if path.endswith('/update.zip'): archive_requests[path] = archive_requests.get(path,0)+1
        super().do_GET()
with tempfile.TemporaryDirectory(prefix='macos-x-private-sparkle-') as tmp:
    root = pathlib.Path(tmp); os.chmod(root,0o700)
    seed_script = root/'Keys.swift'
    seed_script.write_text('import Foundation\nimport CryptoKit\nlet key = Curve25519.Signing.PrivateKey()\ntry key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)\ntry key.publicKey.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)\n')
    subprocess.run(['swift',str(seed_script),str(root/'key'),str(root/'public')],check=True)
    os.chmod(root/'key',0o600)
    executable = root/'Fixture'
    subprocess.run(['xcrun','swiftc','-parse-as-library','-I',str(binary/'Modules'),*map(str,(binary/'MacOSXCore.build').glob('*.swift.o')),
                    '-F',str(framework),'-framework','Sparkle','-Xlinker','-rpath','-Xlinker','@executable_path/../Frameworks',
                    str(repo/'Sources/MacOSX/Shared/ApplicationLifecycle.swift'),str(repo/'Sources/MacOSX/Updates/UpdateUserDriver.swift'),str(repo/'Sources/MacOSX/Updates/VerifiedUpdateArchive.swift'),str(repo/'Sources/MacOSX/Updates/UpdateArchiveRelay.swift'),str(repo/'tools/update-sparkle-lifecycle.swift'),'-o',str(executable)],check=True)
    server = http.server.ThreadingHTTPServer(('127.0.0.1',0),functools.partial(QuietHandler,directory=str(root)))
    thread = threading.Thread(target=server.serve_forever,daemon=True); thread.start()
    try:
        for hidden in ['/key','/public','/Keys.swift','/']:
            try:
                urllib.request.urlopen(f'http://127.0.0.1:{server.server_port}'+hidden,timeout=5)
                raise AssertionError('Private test files were exposed')
            except urllib.error.HTTPError as error:assert error.code==404
        for mode in ['ordinary','forced','handoff','tampered']:
            tampered = mode == 'tampered'
            identifier='cc.anjing.sparkle-lifecycle.fixture.'+uuid.uuid4().hex
            case = root/identifier;case.mkdir()
            app=case/'Fixture.app';contents=app/'Contents';(contents/'MacOS').mkdir(parents=True)
            shutil.copy2(executable,contents/'MacOS/Fixture')
            subprocess.run(['/usr/bin/ditto',str(framework/'Sparkle.framework'),str(contents/'Frameworks/Sparkle.framework')],check=True)
            feed=f'http://127.0.0.1:{server.server_port}/{identifier}/appcast.xml'
            info=dict(CFBundleIdentifier=identifier,CFBundleExecutable='Fixture',CFBundleName='Private Update Fixture',CFBundlePackageType='APPL',CFBundleVersion='1',CFBundleShortVersionString='1',LSUIElement=True,SUFeedURL=feed,SUPublicEDKey=(root/'public').read_text(),SUEnableAutomaticChecks=False,SUAutomaticallyUpdate=False,SUAllowsAutomaticUpdates=False,SURequireSignedFeed=True,SUSignedFeedFailureExpirationInterval=0,SUVerifyUpdateBeforeExtraction=True,SUShowReleaseNotes=False,NSAppTransportSecurity={'NSAllowsLocalNetworking':True})
            def write_bundle(version):
                info['CFBundleVersion']=str(version);info['CFBundleShortVersionString']=str(version)
                (contents/'Info.plist').write_bytes(plistlib.dumps(info))
                subprocess.run(['/usr/bin/codesign','--force','--sign','-',str(app)],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
            write_bundle(2)
            archive=case/'update.zip'
            subprocess.run(['/usr/bin/ditto','-c','-k','--sequesterRsrc','--keepParent',str(app),str(archive)],check=True)
            signature=subprocess.check_output([str(sign),'--ed-key-file',str(root/'key'),'-p',str(archive)],text=True).strip()
            archive_url=f'http://127.0.0.1:{server.server_port}/{identifier}/update.zip'
            (case/'appcast.xml').write_text(f'<?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>Private Fixture</title><item><title>2</title><sparkle:version>2</sparkle:version><sparkle:shortVersionString>2</sparkle:shortVersionString><enclosure url="{archive_url}" sparkle:edSignature="{signature}" length="{archive.stat().st_size}" type="application/octet-stream"/></item></channel></rss>')
            subprocess.run([str(sign),'--ed-key-file',str(root/'key'),str(case/'appcast.xml')],check=True,stdout=subprocess.DEVNULL)
            if tampered:
                with archive.open('r+b') as f:f.seek(64);x=f.read(1);f.seek(64);f.write(bytes([x[0]^1]))
            write_bundle(1)
            report=case/'report.json'
            try:
                try:
                    with (case/'run.log').open('w') as log:
                        result=subprocess.run([str(contents/'MacOS/Fixture'),str(report),mode],cwd=case,stdout=log,stderr=log,timeout=60)
                except subprocess.TimeoutExpired:
                    print((case/'run.log').read_text(errors='replace')[-6000:],flush=True);raise
                if result.returncode != (-9 if mode=='forced' else 0) or not report.exists():
                    print((case/'run.log').read_text(errors='replace')[-5000:]);raise AssertionError('Private Sparkle did not complete')
                result=json.loads(report.read_text());assert result['windows']==0 and result['cacheReady'] != tampered and result['signatureRejected'] == tampered,result
                assert result['sdkDownloads'] == (1 if mode=='handoff' else 0),result
                assert archive_requests.get('/'+identifier+'/update.zip') == 1, 'Handoff redownloaded ZIP instead of using verified cache'
                assert result['approved'] == (mode=='handoff') and result['cancelledInstaller'] == (mode=='handoff'),result
                time.sleep(2)  # Test-only grace after host exit, catches unintended install-on-quit.
                assert plistlib.loads((contents/'Info.plist').read_bytes())['CFBundleVersion']=='1','Unapproved update installed on quit'
                print('PASS real Sparkle:',mode,'verified-cache / consent-gated handoff / no unapproved installation',flush=True)
            finally:
                # Only processes naming this unique private host, never another updater.
                for line in subprocess.check_output(['ps','-axo','pid=,command='],text=True).splitlines():
                    parts=line.strip().split(None,1)
                    if len(parts)==2 and identifier in parts[1] and int(parts[0]) != os.getpid():
                        try:os.kill(int(parts[0]),signal.SIGTERM)
                        except ProcessLookupError:pass
                # Only this generated fixture's domain/caches, never installed app settings.
                subprocess.run(['defaults','delete',identifier],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                for relative in ['Library/Caches','Library/Application Support']:
                    cache=pathlib.Path.home()/relative/identifier
                    if cache.exists():shutil.rmtree(cache)
    finally:
        server.shutdown();server.server_close();thread.join()
