import hashlib, os, tempfile, unittest
from pathlib import Path
from local_block import CEILING,SECTOR,pack,host
class Framing(unittest.TestCase):
 def setUp(self):
    self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.d=Path(self.tmp.name)
    self.readout=self.d/'data';self.raw=self.d/'sparse';self.src=self.d/'source'
    self.record=hashlib.sha256(b'pair').digest();self.src.write_bytes(b'public test data\0'*10)
    with self.raw.open('w+b') as raw,self.src.open('rb') as cap:
        raw.truncate(CEILING);pack(cap,self.record,raw)
 def test_byte_same(self):
    host(self.raw,self.readout,self.record);self.assertEqual(self.readout.read_bytes(),self.src.read_bytes())
 def test_bad_source(self):
    with self.assertRaises(ValueError):host(self.raw,self.readout,bytes(32))
    self.assertFalse(self.readout.exists())
 def test_bad_header(self):
    with self.raw.open('r+b') as f:f.seek(0);f.write(b'!')
    with self.assertRaises(ValueError):host(self.raw,self.readout,self.record)
    self.assertFalse(self.readout.exists())
 def test_wrong_size(self):
    with self.raw.open('r+b') as f:f.truncate(CEILING-1)
    with self.assertRaises(ValueError):host(self.raw,self.readout,self.record)
 def test_damaged_data(self):
    with self.raw.open('r+b') as f:f.seek(SECTOR+5);f.write(b'!')
    with self.assertRaises(ValueError):host(self.raw,self.readout,self.record)
    self.assertFalse(self.readout.exists())
 def test_no_overwrite(self):
    self.readout.write_bytes(b'keep')
    with self.assertRaises(FileExistsError):host(self.raw,self.readout,self.record)
    self.assertEqual(self.readout.read_bytes(),b'keep')
 def test_no_symlink_source(self):
    link=self.d/'link';link.symlink_to(self.raw)
    with self.assertRaises(OSError):host(link,self.readout,self.record)
if __name__=='__main__':unittest.main()
