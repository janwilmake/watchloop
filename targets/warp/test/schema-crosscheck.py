#!/usr/bin/env python3
"""schema-crosscheck.py — check tools/validate-warp against real YAML and a real JSON Schema validator.

tools/validate-warp has to work offline with the standard library only, so it
reads YAML with tools/check-flow's strict subset and Warp's schemas with a small
validator of its own. This script checks both against the real thing, once, by
hand (it needs PyPI, so check-core does not run it):

    uv run --no-project --with pyyaml --with jsonschema \\
        python3 targets/warp/test/schema-crosscheck.py <examples-dir>…

  1. every YAML document of targets/warp/factory reads the same with PyYAML
     as with the subset reader;
  2. every document of each <examples-dir> (a checkout of
     warpdotdev/warp-factory-examples, its examples/ folder) and of the
     generated factory gets the same verdict from validate-warp's validator as
     from jsonschema's Draft202012Validator, on Warp's schema as cached by
     tools/validate-warp --fetch;
  3. so do mutated copies of the generated documents (a wrong type, a missing
     required key, an unknown key, a oneOf broken both ways). An automation
     with both `stage` and `worker` passes both: the schema allows it, and
     validate-warp's structure check (the docs' rule) is what rejects it.

jsonschema ignores Warp's own keywords (x-warp-power-of-two,
x-warp-character-class); a document that only those fail is listed apart.
Exit 0 when every verdict agrees.
"""
import copy
import importlib.machinery
import importlib.util
import json
import os
import re
import sys

import jsonschema
import yaml
from referencing import Registry, Resource

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
FACTORY = os.path.join(ROOT, "targets", "warp", "factory")

_l = importlib.machinery.SourceFileLoader("validate_warp", os.path.join(ROOT, "tools", "validate-warp"))
_s = importlib.util.spec_from_loader("validate_warp", _l)
vw = importlib.util.module_from_spec(_s)
_l.exec_module(vw)

schemas, lk = vw.load_schemas()
if schemas is None:
    raise SystemExit("no cached schema: run tools/validate-warp --fetch first")
registry = Registry().with_resources(
    [(name, Resource.from_contents(doc)) for name, doc in schemas.items()])
mine = vw.Validator(schemas)


def theirs(doc, kind):
    v = jsonschema.Draft202012Validator(schemas[vw.SCHEMA_OF[kind]], registry=registry)
    return [e.message for e in v.iter_errors(doc)]


def ours(doc, kind):
    return mine.errors(doc, schemas[vw.SCHEMA_OF[kind]], vw.SCHEMA_OF[kind])


def yaml_docs(root):
    out = []
    for dirpath, _, names in os.walk(root):
        for n in sorted(names):
            p = os.path.join(dirpath, n)
            rel = os.path.relpath(p, root).replace(os.sep, "/")
            kind = None
            if rel == "factory.yaml":
                kind = "factory"
            elif re.fullmatch(r"(workers|agents)/[^/]+/(worker|agent)\.md", rel):
                kind = "agent"
            elif re.fullmatch(r"automations/[^/]+/automation\.md", rel):
                kind = "automation"
            elif re.fullmatch(r"runners/[^/]+\.yaml", rel):
                kind = "runner"
            if not kind:
                continue
            text = open(p, encoding="utf-8").read()
            if rel.endswith(".md"):
                if not text.startswith("---\n"):
                    out.append((rel, kind, {}, ""))
                    continue
                text = text[4:text.index("\n---\n", 4) + 1]
            out.append((rel, kind, yaml.safe_load(text) or {}, text))
    return out


agree, disagree, warp_only = 0, [], []


def compare(label, doc, kind):
    global agree
    a, b = ours(doc, kind), theirs(doc, kind)
    if bool(a) == bool(b):
        agree += 1
    elif a and not b and all(("power of two" in e or "character outside" in e) for e in a):
        warp_only.append("%s: %s" % (label, "; ".join(a)))
    else:
        disagree.append("%s: validate-warp %s, jsonschema %s" % (label, a or "valid", b or "valid"))
    return a, b


print("# 1. the generated factory: PyYAML and the subset reader read the same")
same = 0
for rel, kind, data, text in yaml_docs(FACTORY):
    sub = vw.cf.parse_yaml(text, os.path.join(FACTORY, rel)) or {}
    if sub == data:
        same += 1
    else:
        disagree.append("%s: PyYAML %s, subset %s" % (rel, json.dumps(data)[:200], json.dumps(sub)[:200]))
print("  %d documents read the same" % same)

print("# 2. verdicts on the generated factory and on warp-factory-examples")
roots = [FACTORY]
for d in sys.argv[1:]:
    roots += sorted(os.path.join(d, x) for x in os.listdir(d) if os.path.exists(os.path.join(d, x, "factory.yaml")))
valid = 0
for r in roots:
    for rel, kind, data, _ in yaml_docs(r):
        a, b = compare("%s/%s" % (os.path.basename(r), rel), data, kind)
        valid += not a and not b
print("  %d documents in %d definitions, %d valid by both" % (agree + len(disagree), len(roots), valid))

print("# 3. mutated copies of the generated documents")
docs = {(rel, kind): data for rel, kind, data, _ in yaml_docs(FACTORY)}
fac = docs[("factory.yaml", "factory")]
mutations = [
    ("schemaVersion a number", "factory", lambda d: d.update(schemaVersion=1)),
    ("a credential strategy that does not exist", "factory", lambda d: d.update(credentialStrategy="ANYONE")),
    ("no repositories", "factory", lambda d: d.pop("repositories")),
    ("an unknown top-level key", "factory", lambda d: d.update(flow="x")),
    ("workerDefaults with model and harness", "factory", lambda d: d["workerDefaults"].update(model="auto")),
    ("workerDefaults with neither", "factory", lambda d: d["workerDefaults"].pop("harness")),
    ("a stage with prompt and stages", "factory",
     lambda d: d["blueprint"]["stages"]["review"].update(stages={"x": {"worker": "review", "prompt": "p", "to": "end"}})),
    ("a stage named end", "factory", lambda d: d["blueprint"]["stages"].update(end={"worker": "foreman", "prompt": "p", "to": "end"})),
    ("an edge without when", "factory", lambda d: d["blueprint"]["stages"]["review"]["to"][0].pop("when")),
    ("harness auth without secretName", "factory", lambda d: d["workerDefaults"]["harness"]["auth"].pop("secretName")),
    ("a harness type that does not exist", "factory", lambda d: d["workerDefaults"]["harness"].update(type="gpt")),
]
autos = [(k, v) for k, v in docs.items() if k[1] == "automation"]
mutations += [
    ("a stage and a worker", ("automations/sweep/automation.md", "automation"), lambda d: d.update(worker="foreman")),
    ("an unknown provider", ("automations/sweep/automation.md", "automation"), lambda d: d["triggers"][0].update(provider="cron")),
    ("an unknown github event", ("automations/pr-merged/automation.md", "automation"),
     lambda d: d["triggers"][0].update(event="pull_request_mergd")),
    ("a filter key of another event", ("automations/pr-merged/automation.md", "automation"),
     lambda d: d["triggers"][0]["filter"].update(conclusions=["failure"])),
    ("skip_bots a list", ("automations/checks-completed/automation.md", "automation"),
     lambda d: d["triggers"][0]["filter"].update(skip_bots=["self"])),
    ("a schedule with seconds", ("automations/sweep/automation.md", "automation"),
     lambda d: d["triggers"][0]["schedule"].update(cron="0 */30 * * * *")),
    ("a network policy with an unknown key", ("workers/foreman/worker.md", "agent"),
     lambda d: d["networkPolicy"].update(allowHosts=["github.com"])),
    ("allowedHosts a string", ("workers/claim/worker.md", "agent"),
     lambda d: d["networkPolicy"].update(allowedHosts="api.linear.app")),
    ("a worker role that does not exist", ("workers/foreman/worker.md", "agent"), lambda d: d.update(workerRole="BOSS")),
    ("an idle timeout of 0", ("workers/review/worker.md", "agent"), lambda d: d.update(idleTimeoutMinutes=0)),
    ("a runner without platform", ("runners/linux-standard.yaml", "runner"), lambda d: d.pop("platform")),
    ("memory 6 GB", ("runners/linux-standard.yaml", "runner"), lambda d: d["instanceShape"].update(memoryGb=6)),
]
for name, where, fn in mutations:
    key = ("factory.yaml", "factory") if where == "factory" else where
    d = copy.deepcopy(docs[key])
    fn(d)
    a, b = compare("mutation: " + name, d, key[1])
    print("  %-40s validate-warp %-8s jsonschema %s" % (name, "rejects" if a else "accepts", "rejects" if b else "accepts"))

print("# result")
from importlib.metadata import version  # noqa: E402
print("  schema %s sha256 %s; jsonschema %s; PyYAML %s" % (lk["version"], lk["sha256"][:12],
                                                          version("jsonschema"), yaml.__version__))
for w in warp_only:
    print("  only Warp's own keywords reject: " + w)
for x in disagree:
    print("  DISAGREE " + x)
print("schema-crosscheck: %d verdicts agree, %d disagree" % (agree, len(disagree)))
sys.exit(1 if disagree else 0)
