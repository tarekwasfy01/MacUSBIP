#!/usr/bin/env python3
"""Loopback USB/IP BOT/SCSI RAM disk for MacUSBIP client diagnostics.

Binds only to 127.0.0.1. All writes stay in process memory and disappear at exit.
"""
import argparse
import socket
import struct
import threading

VERSION = 0x0111
DEVLIST_REQ, DEVLIST_REP = 0x8005, 0x0005
IMPORT_REQ, IMPORT_REP = 0x8003, 0x0003
CMD_SUBMIT, RET_SUBMIT = 1, 3
CMD_UNLINK, RET_UNLINK = 2, 4
BUSID = b"sim-1"
BLOCK = 512
BLOCKS = 32768  # 16 MiB
PARTITION_START = 2048
PARTITION_BLOCKS = BLOCKS - PARTITION_START
DEVICE = struct.pack("<BBHBBBBHHHBBBB", 18, 1, 0x0200, 0, 0, 0, 64,
                     0xCAFE, 0x4001, 0x0100, 1, 2, 3, 1)
CONFIG = (struct.pack("<BBHBBBBB", 9, 2, 32, 1, 1, 0, 0x80, 50) +
          struct.pack("<BBBBBBBBB", 9, 4, 0, 0, 2, 8, 6, 0x50, 0) +
          struct.pack("<BBBBHB", 7, 5, 0x81, 2, 512, 0) +
          struct.pack("<BBBBHB", 7, 5, 0x01, 2, 512, 0))
STRINGS = {0: b"\x04\x03\x09\x04", 1: "MacUSBIP".encode("utf-16le"),
           2: "RAM SCSI Disk".encode("utf-16le"), 3: "RAM000000001".encode("utf-16le")}

class Disk:
    def __init__(self):
        self.data = bytearray(BLOCK * BLOCKS)
        self.sense = (0, 0)
        self.lock = threading.Lock()
        self._format_fat16()

    def _format_fat16(self):
        """Create an MBR partition containing a small, Finder-mountable FAT16 volume."""
        # 4-sector (2 KiB) clusters yield 7,655 data clusters, within FAT16's
        # valid range. Keep all geometry within the 16 MiB volatile disk.
        mbr = memoryview(self.data)[:BLOCK]
        entry = 446
        mbr[entry] = 0x00  # inactive
        mbr[entry + 1:entry + 4] = bytes((0xFE, 0xFF, 0xFF))
        mbr[entry + 4] = 0x06  # FAT16
        mbr[entry + 5:entry + 8] = bytes((0xFE, 0xFF, 0xFF))
        struct.pack_into("<II", mbr, entry + 8, PARTITION_START, PARTITION_BLOCKS)
        mbr[510:512] = b"\x55\xaa"

        reserved = 1
        fats = 2
        sectors_per_fat = 32
        root_entries = 512
        root_sectors = root_entries * 32 // BLOCK
        sectors_per_cluster = 4
        volume_sectors = PARTITION_BLOCKS
        boot = memoryview(self.data)[PARTITION_START * BLOCK:(PARTITION_START + 1) * BLOCK]
        boot[:3] = b"\xeb\x3c\x90"
        boot[3:11] = b"MSDOS5.0"
        struct.pack_into("<HBHBHHBHHHII", boot, 11,
                         BLOCK, sectors_per_cluster, reserved, fats, root_entries,
                         volume_sectors, 0xF8, sectors_per_fat, 32, 64,
                         0, 0)
        boot[36] = 0x80
        boot[38] = 0x29
        struct.pack_into("<I", boot, 39, 0x4D555349)
        boot[43:54] = b"MACUSBIP   "
        boot[54:62] = b"FAT16   "
        boot[510:512] = b"\x55\xaa"

        fat_start = PARTITION_START + reserved
        for copy in range(fats):
            start = (fat_start + copy * sectors_per_fat) * BLOCK
            self.data[start:start + 4] = b"\xf8\xff\xff\xff"
        root_start = fat_start + fats * sectors_per_fat
        root = memoryview(self.data)[root_start * BLOCK:(root_start + root_sectors) * BLOCK]
        root[:11] = b"MACUSBIP   "
        root[11] = 0x08  # volume label

    def command(self, cdb, payload=b""):
        op = cdb[0]
        if op == 0x00 or op in (0x1e, 0x35): return b"", 0
        if op == 0x12:
            n = cdb[4]
            out = bytearray(36); out[0:5] = bytes((0, 0x80, 5, 2, 31))
            out[8:16] = b"MACUSBIP"; out[16:32] = b"RAM SCSI DISK   "; out[32:36] = b"1.0 "
            return bytes(out[:n]), 0
        if op == 0x03:
            n = cdb[4]; key, asc = self.sense
            out = bytearray(18); out[0] = 0x70; out[2] = key; out[7] = 10; out[12] = asc
            self.sense = (0, 0); return bytes(out[:n]), 0
        if op == 0x1a:
            n = cdb[4]; out = b"\x03\x00\x00\x00"; return out[:n], 0
        if op == 0x25:
            return struct.pack(">II", BLOCKS - 1, BLOCK), 0
        if op in (0x28, 0x2a):
            lba = struct.unpack(">I", cdb[2:6])[0]
            count = struct.unpack(">H", cdb[7:9])[0]
            start, end = lba * BLOCK, (lba + count) * BLOCK
            if end > len(self.data): self.sense = (5, 0x21); return b"", 1
            with self.lock:
                if op == 0x28: return bytes(self.data[start:end]), 0
                if len(payload) != end - start: self.sense = (5, 0x24); return b"", 1
                self.data[start:end] = payload
            print(f"WRITE_10 RAM-only lba={lba} blocks={count} bytes={len(payload)}")
            return b"", 0
        if op == 0x9e and (cdb[1] & 0x1f) == 0x10:
            return struct.pack(">QQI", BLOCKS - 1, BLOCK, 0), 0
        self.sense = (5, 0x20)
        return b"", 1

class BOT:
    def __init__(self): self.disk=Disk(); self.data_in=b""; self.csw=b""; self.write=None
    def out(self, data):
        if self.write is not None:
            tag, length, cdb, buf = self.write
            buf.extend(data)
            if len(buf) >= length:
                _, status = self.disk.command(cdb, bytes(buf[:length]))
                self.csw = struct.pack("<IIIB", 0x53425355, tag, max(0,length-len(buf)), status)
                self.write=None
            return
        if len(data) != 31 or struct.unpack_from("<I", data)[0] != 0x43425355:
            print("BOT_RESET_REQUIRED malformed CBW"); self.csw=b""; return
        _, tag, length, flags, lun, cdb_len = struct.unpack_from("<IIIBBB", data)
        cdb=data[15:15+min(cdb_len,16)]; op=cdb[0] if cdb else 0xff
        print(f"CBW tag={tag} opcode=0x{op:02x} lun={lun} bytes={length} in={bool(flags&0x80)}")
        if length and not flags & 0x80:
            self.write=(tag,length,cdb,bytearray()); return
        response,status=self.disk.command(cdb)
        self.data_in=response[:length]
        residue=max(0,length-len(self.data_in))
        self.csw=struct.pack("<IIIB",0x53425355,tag,residue,status)
    def inp(self, n):
        if self.data_in:
            chunk,self.data_in=self.data_in[:n],self.data_in[n:]
            return chunk
        if self.csw:
            chunk,self.csw=self.csw[:n],b""
            return chunk
        return b""

def recv_exact(s,n):
    b=bytearray()
    while len(b)<n:
        part=s.recv(n-len(b))
        if not part: raise ConnectionError("peer closed")
        b.extend(part)
    return bytes(b)

def devinfo():
    path=b"/devices/macusbip/ramdisk".ljust(256,b"\0")
    busid=BUSID.ljust(32,b"\0")
    fixed=struct.pack(">IIIHHHBBBBBB",1,1,3,0xCAFE,0x4001,0x0100,0,0,0,1,1,1)
    return path+busid+fixed

def rep_submit(s, hdr, status, data=b"", actual=None):
    _,seq,devid,direction,ep=struct.unpack_from(">IIIII",hdr)
    actual = len(data) if actual is None else actual
    ret=struct.pack(">IIIIIiiiii8s",RET_SUBMIT,seq,devid,direction,ep,status,actual,0,0,0,hdr[40:48])
    s.sendall(ret+data)

def control(setup):
    typ,req,val,idx,n=struct.unpack("<BBHHH",setup)
    if typ==0x80 and req==6:
        dt,di=val>>8,val&255
        if dt==1: return DEVICE[:n]
        if dt==2: return CONFIG[:n]
        if dt==3:
            raw=STRINGS.get(di,b"")
            out=raw if di==0 else bytes((len(raw)+2,3))+raw
            return out[:n]
    if typ==0xa1 and req==0xfe: return b"\0"[:n]
    if typ==0x21 and req==0xff: return b""
    if req==0 and typ & 0x80: return b"\0\0"[:n]
    if req==8: return b"\1"[:n]
    if req==10: return b"\0"[:n]
    if req in (9,11,1): return b""
    raise OSError("unsupported control request")

def client(conn):
    bot=BOT()
    try:
        ver,op,status=struct.unpack(">HHI",recv_exact(conn,8))
        if ver!=VERSION: return
        if op==DEVLIST_REQ:
            conn.sendall(struct.pack(">HHII",VERSION,DEVLIST_REP,0,1)+devinfo()+bytes((8,6,0x50,0)))
            return
        if op!=IMPORT_REQ: return
        bid=recv_exact(conn,32).split(b"\0",1)[0]
        if bid!=BUSID: conn.sendall(struct.pack(">HHI",VERSION,IMPORT_REP,1)); return
        conn.sendall(struct.pack(">HHI",VERSION,IMPORT_REP,0)+devinfo())
        while True:
            hdr=recv_exact(conn,48); cmd=struct.unpack_from(">I",hdr)[0]
            if cmd==CMD_SUBMIT:
                _,seq,dev,direction,ep,flags,length,frame,np,interval=struct.unpack_from(">IIIIIiIIii",hdr)
                setup=hdr[40:48]
                outdata=recv_exact(conn,length) if direction==0 and length else b""
                try:
                    if ep==0: data=control(setup)
                    elif ep==1 and direction==0: bot.out(outdata); data=b""
                    elif ep==1 and direction==1: data=bot.inp(length)
                    else: raise OSError("invalid endpoint/direction")
                    rep_submit(conn,hdr,0,data if direction else b"", actual=len(data) if direction else length)
                except OSError:
                    rep_submit(conn,hdr,-32)
            elif cmd==CMD_UNLINK:
                seq=struct.unpack_from(">I",hdr,4)[0]
                conn.sendall(struct.pack(">IIIIIi24s",RET_UNLINK,seq,0,0,0,-104,b"\0"*24))
            else: break
    except (ConnectionError, OSError, struct.error): pass
    finally: conn.close()

def main():
    p=argparse.ArgumentParser(description=__doc__); p.add_argument("--port",type=int,default=3241); a=p.parse_args()
    srv=socket.socket(); srv.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); srv.bind(("127.0.0.1",a.port)); srv.listen()
    print(f"RAM-disk USB/IP simulator on 127.0.0.1:{srv.getsockname()[1]}; {BLOCKS*BLOCK} bytes, volatile", flush=True)
    while True:
        c,_=srv.accept(); threading.Thread(target=client,args=(c,),daemon=True).start()
if __name__=="__main__": main()
