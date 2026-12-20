import copy, json, pathlib, tempfile, unittest, uuid
from gate import seed, check_results, check_summary, file, assert_empty, SEED, RESULT
from pins import pins
P=pathlib.Path
class Gate(unittest.TestCase):
    def setUp(self):
        self.id=str(uuid.uuid4())
        self.task={'id':self.id,'status':'completed','kind':'workspace.read','result':RESULT,'input':{'path':'omh-local-workspace.txt'},'attempts':1}
    def snap(self,t): return json.dumps({'version':2,'tasks':[t]}).encode()
    def test_exact_seed(self): self.assertEqual(seed(self.snap(self.task)),self.id)
    def test_invalid_or_replayed(self):
        for k,v in [('id','arbitrary'),('status','queued'),('kind','mkdir'),('input',{'path':'private'}),('attempts',2),('result','ok')]:
            with self.subTest(k=k),self.assertRaises(ValueError):seed(self.snap(dict(self.task,**{k:v})))
    def test_empty_active_queue(self):
        assert_empty(None);assert_empty(b'{"version":2,"tasks":[]}')
        with self.assertRaises(ValueError):assert_empty(self.snap(self.task))
    def node(self,name=SEED,result='Passed'):return {'nodeType':'Test Case','nodeIdentifier':'OpenMindEmbeddedUITests/RetainedHistoryTests/'+name+'()','result':result}
    def test_expected_xctest(self):check_results({'children':[self.node()]},SEED)
    def test_bad_xctest(self):
        for items in [[],[self.node(result='Skipped')],[self.node(),self.node()],[self.node(name='different')],[self.node(result='Failed')]]:
            with self.subTest(items=items),self.assertRaises(ValueError):check_results({'children':items},SEED)
    def test_summary_requires_one_pass_and_zero_skips(self):
        summary={'totalTestCount':1,'passedTests':1,'failedTests':0,'skippedTests':0,'expectedFailures':0,'result':'Passed'}
        check_summary(summary)
        for k in ['failedTests','skippedTests','expectedFailures']:
            with self.subTest(key=k),self.assertRaises(ValueError):check_summary(dict(summary,**{k:1}))
        for k in summary:
            with self.subTest(missing=k),self.assertRaises(ValueError):check_summary({a:v for a,v in summary.items() if a!=k})
    def test_path_rejects_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            d=P(tmp);(d/'plain').write_text('synthetic');(d/'linked').symlink_to(d/'plain')
            self.assertEqual(file(d,P('plain'),20),b'synthetic')
            self.assertIsNone(file(d,P('missing'),20,True))
            with self.assertRaises(ValueError):file(d,P('linked'),20)
            with self.assertRaises(ValueError):file(d,P('plain'),2)
            (d/'folder').symlink_to(d,target_is_directory=True)
            with self.assertRaises(ValueError):file(d,P('folder/plain'),20)
    def test_duplicate_workflow_pin(self):
        with self.assertRaises(ValueError):pins('old',"  EMBEDDED_BASE_SHA: '"+'a'*40+"'\n"*2)
if __name__=='__main__': unittest.main()
