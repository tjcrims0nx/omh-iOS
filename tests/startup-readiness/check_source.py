"""Source wiring checks only; not WebKit or simulator evidence."""
from pathlib import Path
import unittest

repo = Path(__file__).resolve().parents[2]
root = (repo / "app/OMHRootViewController.m").read_text()
overlay = (repo / "app/OMHStatusOverlayView.m").read_text()
metrics = (repo / "app/OMHStartupMetrics.m").read_text()

def body(src, begin, end):
    return src.split(begin, 1)[1].split(end, 1)[0]

class SourceWiring(unittest.TestCase):
    def test_current_loaded_navigation_saved(self):
        start = body(root, "- (void)loadHarness {", "- (void)retirePageAttempt")
        self.assertIn("self.startupNavigation = [self.webView loadRequest:req];", start)
        self.assertIn("[self retirePageAttempt]", start)
        self.assertIn("self.requiresManualReload = NO", start)
        self.assertIn("if (!self.startupNavigation)", start)
        self.assertIn("[self requireManualPageReload:", start)

    def test_main_document_identity_and_input(self):
        method = body(root, "decidePolicyForNavigationResponse:", "didStartProvisionalNavigation:")
        for word in ("response.isForMainFrame", "self.startupNavigation", "http.statusCode",
                     "isCurrentEntryDocumentURL:http.URL", "text/html",
                     "response.canShowMIMEType", "Content-Disposition", "WKNavigationResponsePolicyCancel"):
            self.assertIn(word, method)
        self.assertLess(method.index("OMHStartupDocumentOK"), method.index("WKNavigationResponsePolicyAllow"))
        entry = body(root, "- (BOOL)isCurrentEntryDocumentURL:", "decidePolicyForNavigationAction:")
        for word in ("isCurrentLocalWorkspaceURL:url", "url.path", "baseURL.path",
                     "url.query == nil", "url.user == nil", "url.password == nil"):
            self.assertIn(word, entry)

    def test_receipt_current_commit_and_stale_finish(self):
        self.assertIn("navigation == self.startupNavigation", body(root, "didCommitNavigation:", "didFinishNavigation:"))
        finish = body(root, "didFinishNavigation:", "didFailProvisionalNavigation:")
        for condition in ("navigation == self.startupNavigation", "self.startupDocumentCommitted",
                          "OMHBootPhaseReady", "OMHHarnessStateReady", "isCurrentEntryDocumentURL:webView.URL"):
            self.assertIn(condition, finish)
        stale = body(finish, "if (outcome == OMHStartupFinishIgnore)", "if (outcome == OMHStartupFinishInvalid)")
        self.assertIn("return;", stale)
        self.assertNotIn("requireManualPageReload", stale)
        self.assertNotIn("self.startupNavigation =", stale)
        self.assertNotIn("[self.overlay hide]",stale)

    def test_invalid_current_completion_does_not_leave_loading(self):
        finish = body(root, "didFinishNavigation:", "didFailProvisionalNavigation:")
        invalid = body(finish, "if (outcome == OMHStartupFinishInvalid)", "self.startupNavigation = nil;")
        self.assertIn("[self requireManualPageReload:", invalid)
        self.assertIn("return;",invalid)
        self.assertNotIn("[self.overlay hide]",invalid)
        failure = body(root,"- (void)requireManualPageReload:", "- (void)sceneDidBecomeActive")
        self.assertIn("[self retirePageAttempt];",failure)
        self.assertIn("self.requiresManualReload = YES",failure)
        self.assertIn("[self.overlay showFailure:",failure)
        self.assertNotIn("[self loadHarness]",failure)
        retire = body(root, "- (void)retirePageAttempt", "- (void)requireManualPageReload:")
        for field in ("self.pageLoadGeneration++","self.startupNavigation = nil","self.startupDocumentCommitted = NO",
                      "self.postStartupNavigation = nil","self.pageLoaded = NO"):
            self.assertIn(field,retire)

    def test_retry_latch_only_cleared_for_new_attempt(self):
        ready = body(root, "case OMHHarnessStateReady:\n", "case OMHHarnessStateFailed:\n")
        self.assertLess(ready.index("self.requiresManualReload && self.loadedPort == h.port"),
                        ready.index("[self loadHarness]"))
        self.assertIn("break;", ready)
        losing = body(root, "if ((boot.phase", "if (boot.phase !=")
        self.assertIn("h.state != OMHHarnessStateReady", losing)
        self.assertIn("[self retirePageAttempt]", losing)
        self.assertIn("self.requiresManualReload = NO", losing)
        self.assertIn("[self loadHarness]", body(root, "- (void)reloadWebView", "- (void)confirmRestart"))

    def test_current_error_vs_stale_or_poststart(self):
        err = body(root, "- (void)handlePageFailure:", "webViewWebContentProcessDidTerminate:")
        for guard in ("navigation == self.startupNavigation", "navigation == self.postStartupNavigation",
                      "self.pageLoaded", "OMHPageFailureReceipt(current, visible, cancelled)"):
            self.assertIn(guard,err)
        ignored = body(err, "if (outcome == OMHPageFailureIgnore)", "// Keep failure evidence local")
        self.assertIn("return;",ignored)
        self.assertNotIn("requireManualPageReload",ignored)
        self.assertIn("[self requireManualPageReload:",err)
        for call in ("[self loadHarness]", "[OMHHarness.shared restart]", "verifyAliveWithCompletion", "dispatch_after"):
            self.assertNotIn(call,err)
        post = body(root, "didStartProvisionalNavigation:", "didCommitNavigation:")
        self.assertIn("self.pageLoaded && !self.startupNavigation", post)
        self.assertIn("self.postStartupNavigation = navigation;",post)

    def test_truthful_document_metric(self):
        finish = body(root,"didFinishNavigation:","didFailProvisionalNavigation:")
        self.assertIn('mark:@"web_document_loaded"',finish)
        self.assertNotIn('mark:@"web_ready"',finish)
        self.assertIn("interactive workspace not yet verified",finish)
        self.assertIn('stages[@"web_document_loaded"]',metrics)
        self.assertIn("web-document=%@ legacy-web=%@", metrics)
        self.assertIn('self.statusDot.accessibilityLabel = @"Local service status"',root)

    def test_overlay_retry_preserves_document_only_scope(self):
        build = body(root, "- (void)buildOverlay", "#pragma mark - Harness state")
        self.assertIn("self.overlay.retryHandler = ^{ [weakSelf retryOverlayFailure]; };", build)
        self.assertNotIn("restart", build)
        retry = body(root, "- (void)retryOverlayFailure", "- (void)reloadWebView")
        for guard in ("self.requiresManualReload", "self.overlay.showingFailure", "OMHBootPhaseReady",
                      "OMHHarnessStateReady", "self.loadedPort != 0 && self.loadedPort == h.port",
                      "OMHHarnessStateFailed || h.state == OMHHarnessStateStopped", "OMHStartupRetryReceipt"):
            self.assertIn(guard, retry)
        self.assertIn("if (action == OMHStartupRetryDocument)\n        [self loadHarness];\n    else if (action == OMHStartupRetryService)\n        [h restart];", retry)
        self.assertEqual(retry.count("restart];"), 1)
        self.assertEqual(root.count("retryOverlayFailure"), 2)  # definition and explicit tap only
        self.assertNotIn("dispatch_after", retry)
        failure = body(root, "- (void)requireManualPageReload:", "- (void)sceneDidBecomeActive")
        self.assertIn("[self.overlay setDocumentRetryAvailable:YES]", failure)
        state = body(root, "- (void)applyHarnessState", "- (void)loadHarness")
        self.assertIn("if (self.requiresManualReload && self.loadedPort != 0 && self.loadedPort == h.port)\n        [self.overlay setDocumentRetryAvailable:YES];\n    else\n        [self.overlay setServiceRetryAvailable:self.terminalButton.enabled];", state)
        docmode = body(overlay, "- (void)setDocumentRetryAvailable:", "- (UIButton *)buttonWithTitle:")
        self.assertIn("Reloads the workspace document without restarting the service.", docmode)

    def test_document_retry_does_not_reach_legacy_start_on_readiness_change(self):
        retry = body(root, "- (void)retryOverlayFailure", "- (void)reloadWebView")
        direct = body(retry, "if (action == OMHStartupRetryDocument)", "else if (action == OMHStartupRetryService)")
        self.assertEqual(direct.strip(), "[self loadHarness];")
        self.assertNotIn("[self reloadWebView]", retry)
        start = body(root, "- (void)loadHarness {", "- (void)retirePageAttempt")
        guarded = ("if (!OMHCanLoadLocalDocument(url != nil, OMHBootCoordinator.shared.phase == OMHBootPhaseReady,\n"
                   "        OMHHarness.shared.state == OMHHarnessStateReady))\n        return;")
        self.assertLess(start.index(guarded), start.index("[self.webView loadRequest:req]"))
        for forbidden in ("[self reloadWebView]", " start]", " restart]"):
            self.assertNotIn(forbidden, start)
        # Distinguish this path from the existing menu command, which can start a stopped service.
        self.assertIn("[OMHHarness.shared start]", body(root, "- (void)reloadWebView", "- (void)confirmRestart"))

    def test_stale_animation_completion(self):
        for start, end in (("- (void)showStarting:", "- (void)setDeterminateProgress"),
                           ("- (void)showFailure:", "- (void)hide")):
            self.assertIn("self.presentationGeneration++;", body(overlay,start,end))
        self.assertIn("finished && generation == self.presentationGeneration", overlay)

if __name__ == "__main__":
    unittest.main()
