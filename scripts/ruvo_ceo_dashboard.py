"""Local, read-only CEO dashboard; no secrets, network calls or release authorization."""
import html
from pathlib import Path
from ruvo_execution_control import read, continuation

def render(memory):
    tasks = memory["TASK_REGISTRY.json"]["tasks"]
    summary = continuation(memory["TASK_REGISTRY.json"])
    esc = lambda value: html.escape(str(value), quote=True)
    rows = []
    for task in tasks:
        links = []
        for e in task["evidence"]:
            url = e.get("url", "")
            if url.startswith("https://github.com/mnrgaming110-hub/Ruvo/actions/runs/") and url.rsplit("/",1)[-1].isdigit():
                links.append('<a href="' + esc(url) + '">' + esc(e.get("result","")) + " / " + esc(e.get("commit","")[:12]) + "</a>")
        rows.append("<tr><td>"+esc(task["id"])+"</td><td>"+esc(task["title"])+"</td><td>"+esc(task["status"])+"</td><td>"+esc(", ".join(task["dependencies"]))+"</td><td>"+", ".join(links)+"</td></tr>")
    return ('<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>RUVO CEO ledger</title><style>body{font:16px system-ui;margin:2rem;color:#202124}table{border-collapse:collapse;width:100%}td,th{padding:.6rem;border:1px solid #ddd;text-align:left}a{color:#a43e00}</style><h1>RUVO CEO Command Center</h1><p>Verified registered tasks: '
            +str(len(summary["verified"]))+" / "+str(len(tasks))+". Not a release qualification.</p><p>Eligible: "+esc(", ".join(summary["eligible"]))+"</p><p>Active: "+esc(", ".join(summary["active"]))+"</p><table><thead><tr><th>ID</th><th>Task</th><th>Status</th><th>Dependencies</th><th>Evidence</th></tr></thead><tbody>"+"".join(rows)+"</tbody></table></html>")

if __name__ == "__main__":
    print(render(read(Path(__file__).resolve().parents[1])))
