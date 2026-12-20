#!/usr/bin/env python3
"""Use only an explicitly named ephemeral QEMU data disk, never sockets or public storage."""
import hashlib, hmac, io, os, re, stat, struct, sys
from pathlib import Path
HEADER=struct.Struct('>8sQ32s32s')
SIGN=b'OMHLOCAL'
CEILING=768*1024*1024
SECTOR=4096
def require(ok,message):
    if not ok: raise ValueError(message)
def digest(f):
    h=hashlib.sha256()
    for block in iter(lambda:f.read(1024*1024),b''):h.update(block)
    return h.digest()
def fingerprint(raw):
    require(bool(re.fullmatch('[a-f0-9]{64}',raw)),'bad source receipt')
    return bytes.fromhex(raw)
def regular(path,flags=os.O_RDONLY):
    require(hasattr(os,'O_NOFOLLOW'),'no safe file open')
    fd=os.open(path,flags|os.O_NOFOLLOW)
    try:require(stat.S_ISREG(os.fstat(fd).st_mode),'not regular')
    except Exception:os.close(fd);raise
    return fd
def pack(capsule,record,sink):
    st=os.fstat(capsule.fileno())
    require(stat.S_ISREG(st.st_mode) and 1<=st.st_size<=CEILING-SECTOR,'invalid size')
    content=digest(capsule);capsule.seek(0)
    sink.seek(SECTOR)
    for b in iter(lambda:capsule.read(1024*1024),b''):sink.write(b)
    sink.flush();os.fsync(sink.fileno())
    # Commit the header last so partially written data never looks valid.
    sink.seek(0);sink.write(HEADER.pack(SIGN,st.st_size,content,record).ljust(SECTOR,b'\0'));sink.flush();os.fsync(sink.fileno())
def unpack(src,target,expected):
    st=os.fstat(src.fileno());require(stat.S_ISREG(st.st_mode) and st.st_size==CEILING,'wrong data disk')
    src.seek(0); head=src.read(SECTOR);sig,size,content,record=HEADER.unpack(head[:HEADER.size])
    require(sig==SIGN and 1<=size<=CEILING-SECTOR and head[HEADER.size:]==bytes(SECTOR-HEADER.size),'invalid header')
    require(hmac.compare_digest(record,expected),'wrong source record')
    left=size;h=hashlib.sha256()
    while left:
        data=src.read(min(left,1024*1024));require(data,'truncated capsule');h.update(data);target.write(data);left-=len(data)
    require(hmac.compare_digest(h.digest(),content),'corrupt capsule')
def guest(capsule,record):
    import fcntl
    require(sys.platform.startswith('linux'),'not in Linux build VM')
    dev='/dev/disk/by-id/virtio-omh-term-capsule-v1';actual=Path(dev).resolve(strict=True)
    require(actual.parent==Path('/dev') and re.fullmatch('vd[a-z]+',actual.name),'unexpected ephemeral data disk')
    require(Path('/sys/class/block',actual.name,'serial').read_text().strip()=='omh-term-capsule-v1','serial does not match')
    fd=os.open(actual,os.O_RDWR|os.O_NOFOLLOW|os.O_EXCL) # Linux refuses a mounted or already claimed block device.
    try:
        require(stat.S_ISBLK(os.fstat(fd).st_mode) and struct.unpack('=Q',fcntl.ioctl(fd,0x80081272,b'\0'*8))[0]==CEILING,'not exact dedicated data disk')
        with os.fdopen(regular(capsule),'rb') as s, os.fdopen(fd,'r+b',closefd=False) as out:pack(s,record,out)
    finally:os.close(fd)
def host(path,out,record):
    with os.fdopen(regular(path),'rb') as src, open(out,'xb') as dest:
        try:unpack(src,dest,record)
        except Exception:
            dest.close();Path(out).unlink(missing_ok=True);raise
if __name__=='__main__':
    mode=sys.argv[1]
    if mode=='guest' and len(sys.argv)==4:guest(sys.argv[2],fingerprint(sys.argv[3]))
    elif mode=='host' and len(sys.argv)==5:host(sys.argv[2],sys.argv[3],fingerprint(sys.argv[4]))
    else:raise SystemExit('usage: local_block.py guest <capsule> <source-record-sha> | host <raw-disk> <new-capsule> <source-record-sha>')
