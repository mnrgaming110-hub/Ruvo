import unittest
from ruvo_execution_control import eligible, claim, finish, reopen, validate

class ExecutionControlTests(unittest.TestCase):
    def setUp(self):
        self.evidence = {"result":"success","commit":"a"*40,"url":"https://github.com/mnrgaming110-hub/Ruvo/actions/runs/1"}
        self.r = {"tasks":[{"id":i,"status":s,"dependencies":d,"lock":None,"failed_solutions":[],"evidence":[self.evidence] if s=="verified" else []} for i,s,d in [("a","verified",[]),("b","pending",["a"]),("c","pending",["b"]),("d","pending",[])]]}
    def test_dependencies_and_duplicate_claim(self):
        self.assertEqual(eligible(self.r), ["b","d"])
        claim(self.r, ["b"], "worker", "fix1")
        with self.assertRaises(ValueError):
            claim(self.r, ["d"], "other", "fix2")
        with self.assertRaises(ValueError):
            finish(self.r,"b","other","verified",self.evidence)
        finish(self.r,"b","worker","verified",self.evidence)
        self.assertEqual(eligible(self.r),["c","d"])
    def test_failed_solution(self):
        claim(self.r,["b"],"worker","fix1")
        finish(self.r,"b","worker","failed")
        self.r["tasks"][1]["status"]="pending"
        with self.assertRaises(ValueError):
            claim(self.r,["b"],"worker","fix1")
    def test_regression(self):
        claim(self.r,["b"],"worker","fix1")
        finish(self.r,"b","worker","verified",self.evidence)
        with self.assertRaises(ValueError):
            reopen(self.r,"a",{})
        reopen(self.r,"a",dict(self.evidence,result="failure"))
        self.assertEqual(eligible(self.r),["a","d"])
    def test_cycle(self):
        self.r["tasks"][0]["dependencies"]=["b"]
        with self.assertRaises(ValueError):
            validate(self.r)

    def test_transaction_updates_handover_without_mutating_input(self):
        from ruvo_execution_control import update_ledger
        data = {"TASK_REGISTRY.json": self.r, "PROJECT_STATE.json": {},
                "ERROR_HISTORY.json": {"failed_solutions":[]}, "VERIFICATION_LOG.md": "", "HANDOVER.md": ""}
        claimed = update_ledger(data,"claim","worker",ids=["b"],solution="fix")
        self.assertIn("Active: b", claimed["HANDOVER.md"])
        self.assertEqual(eligible(self.r), ["b","d"])
        done = update_ledger(claimed,"finish","worker",key="b",status="verified",evidence=self.evidence)
        self.assertIn("Eligible NEXT: c, d",done["HANDOVER.md"])
        self.assertIn("b",done["PROJECT_STATE.json"]["continuation"]["verified"])

    def test_cli_claim_publishes_only_after_validation(self):
        from unittest.mock import patch
        from ruvo_ledger_cli import main
        data = {"TASK_REGISTRY.json": self.r, "PROJECT_STATE.json": {},
                "ERROR_HISTORY.json": {"failed_solutions":[]}, "VERIFICATION_LOG.md": "", "HANDOVER.md": ""}
        with patch("ruvo_ledger_cli.read", return_value=data), patch("ruvo_ledger_cli.publish", return_value="commit") as push:
            with self.assertRaises(ValueError):
                main(["claim","--owner","worker","--expected-head","a"*40,"--ids","a","--solution","fix"])
            push.assert_not_called()
            self.assertEqual(main(["claim","--owner","worker","--expected-head","a"*40,"--ids","b","--solution","fix"]),0)
            self.assertEqual(push.call_args.args[1]["TASK_REGISTRY.json"]["tasks"][1]["status"],"running")

    def test_real_git_stale_writer_rejected(self):
        import tempfile
        import subprocess
        from pathlib import Path
        from ruvo_execution_control import publish
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            def git(cwd,*args):
                return subprocess.check_output(["git",*args],cwd=cwd,stderr=subprocess.STDOUT,text=True).strip()
            git(root,"init","--bare","remote.git")
            git(root,"clone",str(root/"remote.git"),"one")
            one=root/"one"
            git(one,"config","user.name","Test")
            git(one,"config","user.email","test@example.invalid")
            git(one,"checkout","-b","cloud-engineer/qa-foundation")
            (one/"seed").write_text("seed")
            git(one,"add","seed")
            git(one,"commit","-m","seed")
            git(one,"push","origin","HEAD")
            git(root,"clone","-b","cloud-engineer/qa-foundation",str(root/"remote.git"),"two")
            two=root/"two"
            git(two,"config","user.name","Test")
            git(two,"config","user.email","test@example.invalid")
            head=git(one,"rev-parse","HEAD")
            data={"TASK_REGISTRY.json":self.r,"PROJECT_STATE.json":{},"ERROR_HISTORY.json":{},"HANDOVER.md":"first","VERIFICATION_LOG.md":"test"}
            new=publish(one,data,head)
            self.assertNotEqual(head,new)
            with self.assertRaises(ValueError):
                publish(two,data,head)
            self.assertEqual(git(two,"rev-parse","HEAD"),head)
