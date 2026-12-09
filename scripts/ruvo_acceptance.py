"""Explicit outstanding acceptance evidence; never infer completion from registration."""
GAPS = {
    1: ("live six-agent qualification and scoped audit at candidate commit",),
    2: ("independently verified automatic repair",),
    3: ("isolated database restore and fenced failover",),
    4: ("persistent incident state and live alert delivery",),
    5: ("customer end-to-end staging lifecycle",),
    6: ("rider end-to-end staging lifecycle",),
    7: ("operational CEO dashboard with verified task outcomes",),
    8: ("integrated release qualification and approval",),
}

def acceptance_gaps():
    return [{"phase": phase, "required_evidence": list(gaps), "completion_certified": False}
            for phase, gaps in GAPS.items()]
