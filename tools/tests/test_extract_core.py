"""Tests of tools/extract-core: the flows, the anchors, and that a change to
the rules the units restate stops the extraction.

    python3 -m unittest discover -s tools/tests

Standard library only. Nothing is written: each test edits the sources in
memory and renders.
"""
import importlib.machinery
import importlib.util
import os
import sys
import unittest

sys.dont_write_bytecode = True
TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load(name, filename):
    loader = importlib.machinery.SourceFileLoader(name, os.path.join(TOOLS, filename))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module


extract = load("extract_core", "extract-core")

NEXTSTEP = "runtime/customer/nextstep.py"
NOTE = "runtime/customer/note.py"


class Flows(unittest.TestCase):
    def tearDown(self):
        extract.select("build")

    def test_each_flow_points_at_its_source_and_folder(self):
        extract.select("build")
        self.assertEqual(extract.MAIN, "SKILL.md")
        self.assertTrue(extract.OUT_DIR.endswith(os.path.join("flows", "build")))
        extract.select("customer")
        self.assertEqual(extract.MAIN, "runtime/customer/SKILL.md")
        self.assertTrue(extract.SPEC.endswith(os.path.join("flows", "customer", "extract.yaml")))
        self.assertEqual(extract.SPEC_NAME, "flows/customer/extract.yaml")

    def test_an_unknown_flow_is_an_error(self):
        with self.assertRaises(extract.SpecError):
            extract.select("nope")

    def test_every_flow_is_up_to_date(self):
        for flow in extract.FLOWS:
            extract.select(flow)
            files, _, _, _ = extract.build()
            self.assertEqual(extract.stale(files), [], flow)


class ForbiddenNames(unittest.TestCase):
    """The file names each flow forbids come from forbid_names_from only."""

    def tearDown(self):
        extract.select("build")

    def names(self, spec):
        found = extract.repo_forbids(spec, {extract.MAIN: []}, [])
        return {label[len("file name "):] for label, _ in found if label.startswith("file name ")}

    def test_both_flows_forbid_both_runtimes_file_names(self):
        for flow in extract.FLOWS:
            extract.select(flow)
            names = self.names(extract.load_spec())
            for name in ("gate.sh", "lo-log.sh", "watch-ticket", "nextstep.py", "note.py"):
                self.assertIn(name, names, flow)
            # A nested runtime adds its files' names, not its folders'; the
            # portable parts add none.
            for name in ("customer", "runtime", "upstream.txt", "check-core", "ci.yml", "pr-gate.sh"):
                self.assertNotIn(name, names, flow)

    def test_a_top_level_entry_in_neither_list_stops_the_extraction(self):
        for flow in extract.FLOWS:
            extract.select(flow)
            spec = extract.load_spec()
            spec["forbid_names_not"] = [n for n in spec["forbid_names_not"] if n != "targets"]
            with self.assertRaises(extract.SpecError) as cm:
                extract.repo_forbids(spec, {extract.MAIN: []}, [])
            self.assertIn("targets", str(cm.exception))

    def test_a_listed_path_git_does_not_track_stops_the_extraction(self):
        extract.select("customer")
        spec = extract.load_spec()
        spec["forbid_names_from"] = spec["forbid_names_from"] + ["runtime/nope"]
        with self.assertRaises(extract.SpecError) as cm:
            extract.repo_forbids(spec, {extract.MAIN: []}, [])
        self.assertIn("runtime/nope", str(cm.exception))


class Anchors(unittest.TestCase):
    def test_an_anchor_matches_at_token_boundaries(self):
        rx = extract.anchor_regex("VALUE_DAYS = 7")
        self.assertTrue(rx.search("VALUE_DAYS = 7           # a comment"))
        self.assertTrue(rx.search("VALUE_DAYS = 7\n"))
        for changed in ("VALUE_DAYS = 70", "VALUE_DAYS = 7.5", "MY_VALUE_DAYS = 7", "VALUE_DAYS = 7_0"):
            self.assertFalse(rx.search(changed), changed)

    def test_an_anchor_that_ends_in_punctuation_needs_no_boundary(self):
        self.assertTrue(extract.anchor_regex('"late_after_working_hours": 24,').search(
            '    "late_after_working_hours": 24,  # comment'))

    def test_a_block_is_its_line_and_the_deeper_lines_after_it(self):
        lines = ["x = 1", "def f(a):", "    if a:", "", "        return 1", "    return 2", "",
                 "def g():", "    pass"]
        self.assertEqual(extract.block_of(lines, "def f(a):", "t"), lines[1:6])
        with self.assertRaises(extract.SpecError):
            extract.block_of(lines, "def h(", "t")


class RuleChangesStopTheExtraction(unittest.TestCase):
    """Each edit changes a rule the customer flow restates; render must refuse."""

    def setUp(self):
        extract.select("customer")
        self.spec = extract.load_spec()

    def tearDown(self):
        extract.select("build")

    def render_with(self, source, old, new):
        sources = extract.read_sources(self.spec)
        text = "\n".join(sources[source])
        self.assertEqual(text.count(old), 1, "the test's edit no longer applies: %r" % old)
        sources[source] = text.replace(old, new).split("\n")
        return extract.render(self.spec, sources)

    def assert_stops(self, source, old, new):
        with self.assertRaises(extract.SpecError) as cm:
            self.render_with(source, old, new)
        self.assertIn(source, str(cm.exception))

    def test_unchanged_sources_render(self):
        extract.render(self.spec, extract.read_sources(self.spec))

    def test_dropping_no_ask_while_we_owe_them(self):
        self.assert_stops(NEXTSTEP, '    if s["late_to_them"]:\n        blocked.append(f"we owe them'
                          ' something late ({s[\'late_to_them\'][0][:60]}): deliver first")\n', "")

    def test_changing_the_champion_condition_of_the_usage_call(self):
        self.assert_stops(NEXTSTEP, 'if s["usage_drop"] and "champion" in (s["role"] or "").lower():',
                          'if s["usage_drop"]:')

    def test_disabling_step_one(self):
        self.assert_stops(NEXTSTEP, '    if s["untold_fixes"]:\n        step =',
                          '    if False and s["untold_fixes"]:\n        step =')

    def test_a_constant_that_grows_a_digit(self):
        self.assert_stops(NEXTSTEP, "VALUE_DAYS = 7 ", "VALUE_DAYS = 70 ")

    def test_a_late_rule_constant(self):
        self.assert_stops(NOTE, "BACK_AFTER_WORKING_DAYS = 2", "BACK_AFTER_WORKING_DAYS = 3")

    def test_a_change_inside_late_items(self):
        self.assert_stops(NOTE, 'if last and now > touch_due(last) and not (upcoming and upcoming > now):',
                          'if last and now > touch_due(last):')

    def test_a_change_inside_trust_moves(self):
        self.assert_stops(NOTE, 'every = ME.get("touch_every_days", 21)', 'every = ME.get("touch_every_days", 14)')

    # The escapes a review found when only functions and constants were
    # pinned. The whole files are pinned now, so each one stops too.

    def test_an_arithmetic_tail_on_a_constant(self):
        self.assert_stops(NEXTSTEP, "VALUE_DAYS = 7 ", "VALUE_DAYS = 7 * 2 ")
        self.assert_stops(NEXTSTEP, "OPEN_ASK_DAYS = 14 ", "OPEN_ASK_DAYS = 14 + 14 ")

    def test_a_later_reassignment_of_a_constant(self):
        self.assert_stops(NEXTSTEP, "KNOWN = {", "VALUE_DAYS = 30\nKNOWN = {")

    def test_a_derived_setting(self):
        self.assert_stops(NOTE, 'LATE_HOURS = CFG["late_after_working_hours"]',
                          'LATE_HOURS = CFG["late_after_working_hours"] * 2')

    def test_the_helpers_late_and_the_next_step_use(self):
        edits = [
            (NOTE, 'return reply_by(parse(item["waiting_since"]))',
             'return reply_by(parse(item["waiting_since"])) + dt.timedelta(days=3)'),
            (NOTE, 'return d if item.get("status") == "open" and isinstance(d, dict)',
             'return d if isinstance(d, dict)'),
            (NOTE, '    ip = item.get("in_progress")\n', '    return None\n    ip = item.get("in_progress")\n'),
            (NOTE, 'return sorted(rows, key=lambda e: parse(e["at"]), reverse=True)',
             'return sorted(rows, key=lambda e: parse(e["at"]))'),
            (NOTE, 'return t if t.tzinfo else t.replace(tzinfo=AMS)',
             'return t if t.tzinfo else t.replace(tzinfo=dt.timezone.utc)'),
            (NEXTSTEP, 'if not contact.get("name") or',
             'if contact.get("role") == "user" or not contact.get("name") or'),
        ]
        for source, old, new in edits:
            with self.subTest(new=new):
                self.assert_stops(source, old, new)

    def test_even_a_comment_in_a_pinned_file(self):
        self.assert_stops(NEXTSTEP, "KNOWN = {", "# a comment\nKNOWN = {")

    def test_a_file_the_rules_do_not_come_from_does_not(self):
        spec_sources = extract.read_sources(self.spec)
        self.assertNotIn("runtime/customer/report.py", spec_sources)


if __name__ == "__main__":
    unittest.main()
