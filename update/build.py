"""Build the updater, pin bootstrap hashes and bundle verified KOX assets."""
from pathlib import Path
import gzip, hashlib, io, os, re, subprocess, tarfile
root=Path(__file__).resolve().parents[1]
os.chdir(root)
version=Path("VERSION").read_text().strip()
assert re.fullmatch(r'\d{4}\.\d{2}\.\d{2}\.\d{2,6}',version)
release=Path('update/dist')/version
release.mkdir(parents=True,exist_ok=True)
pub=os.getenv("KOX_PUBLIC_KEY_HEX","")
if pub and not re.fullmatch('[a-fA-F0-9]{64}',pub):
    raise ValueError("Invalid Ed25519 public key")
def sha(f):
    return hashlib.sha256(Path(f).read_bytes()).hexdigest()
def replace(s,pattern,value):
    updated,count=re.subn(pattern,lambda m:m.group(1)+value,s)
    if count!=1: raise ValueError(pattern)
    return updated
archs=['amd64','arm','arm64','mips','mipsle']
installer=Path('install-dns.sh').read_text()
cli=Path('kox-cli.sh').read_text()
for arch in archs:
    binary=release/('kox-update-'+arch)
    env=dict(os.environ,GOOS='linux',GOARCH=arch,CGO_ENABLED='0',GOMIPS='softfloat',GOARM='7')
    subprocess.run(['go','build','-buildvcs=false','-trimpath','-ldflags','-s -w -X main.publicHex='+pub,
        '-o',str(binary.resolve()),'.'],cwd="update",env=env,check=True)
    cli=replace(cli,'(  '+arch+r'\) pinned=)[0-9a-f]{64}',sha(binary))
    installer=replace(installer,'(  '+arch+r'\) expected=)[0-9a-f]{64}',sha('dns/dist/kox-dnsd-'+arch))
for f in ['kox-dns.sh','S23kox-dns']:
    installer=replace(installer,'(get '+re.escape(f)+' )[0-9a-f]{64}',sha(f))
Path('install-dns.sh').write_text(installer)
cli=replace(cli,r'(cut -d.*? -f1\)" = ")[0-9a-f]{64}',sha('install-dns.sh'))
cli=replace(cli,r'(  recovery_sha=)[0-9a-f]{64}',sha('update/S19kox-recover'))
Path('kox-cli.sh').write_text(cli)
(release/'S19kox-recover').write_bytes(Path('update/S19kox-recover').read_bytes())
files=['kox-cli.sh','kox-bot.sh','kox-watchdog.sh','kox-maintenance.sh','kox-lib.sh','99-kox-nat.sh','S90kox-bot','S23kox-dns','kox-dns.sh','kox-dnsd']
for arch in archs:
    archive=release/('kox-'+arch+'.tar.gz')
    with gzip.GzipFile(filename='',fileobj=archive.open('wb'),mode='wb',mtime=0,compresslevel=5) as gz:
        with tarfile.open(fileobj=gz,mode='w',format=tarfile.USTAR_FORMAT) as pack:
            for name in files:
                data=Path('dns/dist/kox-dnsd-'+arch if name=='kox-dnsd' else name).read_bytes()
                h=tarfile.TarInfo(name);h.mode=0o700;h.size=len(data)
                pack.addfile(h,io.BytesIO(data))
    Path(str(archive)+'.digest').write_text(f'KOX-RELEASE-1 {version} {arch} {sha(archive)}\n')
    print(archive,sha(archive))
