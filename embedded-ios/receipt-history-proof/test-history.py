"""Test the production native history archive against a pinned real TaskQueue and isolated negative fixtures."""
import ctypes, json, os, pathlib, subprocess, sys, tempfile, unittest, uuid
binary, harness = map(os.path.abspath, sys.argv[1:3]); del sys.argv[1:3]
READER=ctypes.CDLL(binary); LIBC=ctypes.CDLL(None); LIBC.free.argtypes=[ctypes.c_void_p]; LIBC.free.restype=None
for f in (READER.omh_history_saved, READER.omh_history_review):
    f.argtypes=[ctypes.c_char_p]; f.restype=ctypes.c_void_p
READER.omh_history_save.argtypes=[ctypes.c_char_p,ctypes.c_char_p]; READER.omh_history_save.restype=ctypes.c_int
SEED=pathlib.Path(__file__).resolve().parent/'seed-public-workspace.mjs'
OLD='1'*64; NEW='2'*64
class History(unittest.TestCase):
    def setUp(self):
        td=tempfile.TemporaryDirectory(); self.addCleanup(td.cleanup); self.base=pathlib.Path(td.name)
        self.images=self.base/'EmbeddedOpenMindGuest'; self.images.mkdir()
        self.old=self.image(OLD); self.new=self.image(NEW); self.archive=self.base/'OMHWorkspaceReceipts'
        rev=subprocess.check_output(['git','-C',harness,'rev-parse','HEAD'],text=True).strip()
        self.assertEqual(rev,'0f6648944df1a5fb267ed5e16f4042b4bf66d1d9')
        self.uid=subprocess.check_output(['node',SEED,str(self.old),harness],text=True).strip()
        self.key=OLD+' '+self.uid+'\n'; self.q=self.old/'.omh/tasks.json'
        self.qraw=self.q.read_bytes(); self.queue=json.loads(self.qraw)
    def image(self,sha):
        root=self.images/sha; work=root/'data/root/workspace'; work.mkdir(parents=True)
        (root/'bundled-image.sha256').write_text(sha)
        return work
    def read(self,fn):
        ptr=fn(os.fsencode(self.base))
        if not ptr: return None
        try: return ctypes.string_at(ptr).decode('ascii')
        finally: LIBC.free(ptr)
    def review(self): return self.read(READER.omh_history_review)
    def saved(self): return self.read(READER.omh_history_saved)
    def save(self,sel): return READER.omh_history_save(os.fsencode(self.base),sel.encode())
    def test_authentic_task_review_chosen_save_relaunch_new_image(self):
        self.assertEqual(self.saved(),''); self.assertFalse(self.archive.exists())
        self.assertEqual(self.review(),self.key); self.assertFalse(self.archive.exists())
        self.assertEqual(self.save(self.key),0); self.assertEqual(self.saved(),self.key)
        self.assertEqual(self.save(self.key),0)
        self.assertEqual((self.archive/'v1.index').read_text(),self.key)
        self.assertEqual(self.qraw,self.q.read_bytes()); self.assertFalse((self.new/'.omh').exists())
        # New app launch reads only the saved index, even with the old root offline.
        self.images.rename(self.base/'retained-elsewhere'); self.assertEqual(self.saved(),self.key)
    def test_only_matching_completed_receipt_not_arbitrary_inputs_or_grants(self):
        row=self.queue['tasks'][0]
        for change in ({'status':'queued'}, {'status':'running'}, {'status':'failed'}, {'status':'cancelled'},
                       {'kind':'sandbox.exec'},{'result':'SECRET'}, {'input':{'path':'id_rsa'}}, {'kind':'agent.run'}):
            self.queue['tasks'].append(dict(row,id=str(uuid.uuid4()),**change))
        row.update(secret='SECRET',token='SECRET',approvalSpent={'key':'SECRET'},trace='SECRET')
        self.q.write_text(json.dumps(self.queue)); before=self.q.read_bytes()
        self.assertEqual(self.review(),self.key); self.assertEqual(self.save(self.key),0); self.assertEqual(self.q.read_bytes(),before)
        index=(self.archive/'v1.index').read_bytes()
        self.assertEqual(index,self.key.encode()); self.assertNotIn(b'SECRET',index)
    def test_unknown_removed_forged_and_partial_selection_never_commits(self):
        self.assertNotEqual(self.save(OLD+' '+str(uuid.uuid4())+'\n'),0)
        self.assertNotEqual(self.save('../../'+self.key),0); self.assertFalse(self.archive.exists())
        self.assertEqual(self.review(),self.key); self.q.unlink()
        self.assertNotEqual(self.save(self.key),0); self.assertFalse(self.archive.exists())
    def test_multiple_images_do_not_conflate_same_id(self):
        (self.new/'.omh').mkdir(); (self.new/'.omh/tasks.json').write_bytes(self.qraw)
        second=NEW+' '+self.uid+'\n'; self.assertEqual(self.review(),self.key+second)
        self.assertEqual(self.save(second),0); self.assertEqual(self.saved(),second)
    def test_bad_seal_or_schema_never_repaired(self):
        stamp=self.images/OLD/'bundled-image.sha256'; stamp.write_text(NEW)
        self.assertIsNone(self.review()); self.assertEqual(stamp.read_text(),NEW); stamp.write_text(OLD)
        for blob in (b'not json',b'{"version":1,"tasks":[]}',b'{"version":2,"tasks":{}}',b'\x00'):
            self.q.write_bytes(blob); self.assertIsNone(self.review()); self.assertEqual(self.q.read_bytes(),blob)
    def test_symlink_regular_hardlink_and_fifo_rejected(self):
        target=self.base/'never-follow'; self.q.rename(target); self.q.symlink_to(target)
        self.assertIsNone(self.review()); self.q.unlink(); os.link(target,self.q)
        self.assertIsNone(self.review()); self.q.unlink(); os.mkfifo(self.q)
        self.assertIsNone(self.review()); self.assertEqual(target.read_bytes(),self.qraw)
    def test_directory_link_rejected(self):
        d=self.old/'.omh'; other=self.base/'elsewhere'; d.rename(other); d.symlink_to(other,target_is_directory=True)
        self.assertIsNone(self.review()); self.assertFalse(self.archive.exists())
    def test_oversize_and_duplicate_fail_closed(self):
        self.q.write_bytes(b' '* (2*1024*1024+1)); self.assertIsNone(self.review())
        self.queue['tasks']*=2; self.q.write_text(json.dumps(self.queue)); self.assertIsNone(self.review())
    def test_existing_index_and_malicious_archive_never_replaced(self):
        self.assertEqual(self.save(self.key),0)
        dest=self.archive/'v1.index'; dest.write_text('invalid'); self.assertNotEqual(self.save(self.key),0)
        self.assertEqual(dest.read_text(),'invalid'); self.assertIsNone(self.saved())
        target=self.base/'unrelated'; target.write_text(self.key); dest.unlink(); dest.symlink_to(target)
        self.assertIsNone(self.saved()); self.assertNotEqual(self.save(self.key),0); self.assertEqual(target.read_text(),self.key)
    def test_pending_crash_state_does_not_override_committed_index(self):
        self.assertEqual(self.save(self.key),0); pending=self.archive/'v1.index.pending'; pending.write_bytes(b'partial')
        self.assertEqual(self.saved(),self.key); self.assertEqual(self.save(self.key),0)
        self.assertFalse(pending.exists()); self.assertEqual(self.saved(),self.key)
    def test_digest_images_and_task_limits(self):
        for i in range(24): self.image(('%064x'%i))
        self.assertIsNone(self.review()); self.assertFalse(self.archive.exists())
if __name__=='__main__': unittest.main(verbosity=2)
