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
