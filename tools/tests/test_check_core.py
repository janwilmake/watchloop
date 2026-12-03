"""Tests of tools/check-core: the scopes of the private-term list, the scan,
and the pin of runtime/customer to its upstream.

    python3 -m unittest discover -s tools/tests

Standard library only. The term lists are made up and live in a temporary
folder.
"""
import importlib.machinery
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest import mock

sys.dont_write_bytecode = True
TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
loader = importlib.machinery.SourceFileLoader("check_core", os.path.join(TOOLS, "check-core"))
check = importlib.util.module_from_spec(importlib.util.spec_from_loader("check_core", loader))
loader.exec_module(check)

CUSTOMER_TREE = "65b893e6a299b4931ba7d39a2e682a77841c0be8"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        del check.failures[:]
        del check.warnings[:]

    def tearDown(self):
        self.tmp.cleanup()
        del check.failures[:]
        del check.warnings[:]

    def terms_file(self, text):
        path = os.path.join(self.tmp.name, "terms")
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return path

    def run_quietly(self, fn, *args):
        with redirect_stdout(io.StringIO()) as out:
            fn(*args)
        return out.getvalue()


class Scopes(Base):
    def test_a_block_ends_at_the_first_blank_line(self):
        terms = check.read_terms(self.terms_file("Alpha\n\n[not runtime]\nBeta\n# note\nGamma\n\nDelta\n"))
        self.assertEqual(terms, [("Alpha", False), ("Beta", True), ("Gamma", True), ("Delta", False)])

    def test_a_block_runs_to_the_end_of_the_file(self):
        terms = check.read_terms(self.terms_file("[not  runtime]\nBeta"))
        self.assertEqual(terms, [("Beta", True)])

    def test_a_term_that_starts_with_a_hash_is_escaped(self):
        terms = check.read_terms(self.terms_file("#a comment\n\\#some-channel\n"))
        self.assertEqual(terms, [("#some-channel", False)])

    def test_malformed_scopes_fail(self):
        for text in ("[flow tools]\nBeta\n",       # the old form, and a typo
                     "[not runtim]\nBeta\n",       # a typo
                     "[not flows]\nBeta\n",        # not the one scope
                     "[not runtime tools]\nBeta\n",
                     "[NOT runtime]\nBeta\n",
                     "[not]\nBeta\n",               # no area
                     "[ ]\nBeta\n",                 # empty
                     "[not runtime]\nBeta\n[not runtime]\nGamma\n"):  # a scope inside a block
            with self.assertRaises(check.TermsError, msg=text):
                check.read_terms(self.terms_file(text))

    def test_a_malformed_scope_fails_the_check(self):
        self.run_quietly(check.check_private, self.terms_file("[flows tools]\nZyxwvutsrq\n"), None)
        self.assertTrue(any("term list" in f for f in check.failures))


class Scan(Base):
    # A surname that only runtime/customer's demo data holds. Built here, so
    # this file does not hold it too.
    WORD = "Bak" + "ker"

    def plant(self, name, text):
        """An untracked file in a new folder under runtime/, removed after the test."""
        folder = tempfile.TemporaryDirectory(dir=os.path.join(check.ROOT, "runtime"),
                                             prefix="test-")
        self.addCleanup(folder.cleanup)
        with open(os.path.join(folder.name, name), "w", encoding="utf-8") as f:
            f.write(text)
        return os.path.relpath(os.path.join(folder.name, name), check.ROOT)

    def test_a_term_in_the_repo_fails_and_the_message_hides_it(self):
        self.run_quietly(check.check_private, self.terms_file(self.WORD + "\n"), None)
        self.assertTrue(check.failures)
        self.assertFalse(any(self.WORD in f for f in check.failures))

    def test_a_scoped_term_is_exempt_in_a_pinned_unchanged_folder(self):
        out = self.run_quietly(check.check_private, self.terms_file("[not runtime]\n" + self.WORD + "\n"), None)
        self.assertEqual(check.failures, [])
        self.assertIn("1 scoped, exempt only in runtime/customer/", out)

    def test_a_scoped_term_fails_in_a_new_runtime_folder(self):
        rel = self.plant("notes.md", "met " + self.WORD + " today\n")
        self.run_quietly(check.check_private, self.terms_file("[not runtime]\n" + self.WORD + "\n"), None)
        self.assertEqual(len(check.failures), 1)
        self.assertTrue(check.failures[0].startswith(rel + ":1:"))

    def test_a_scoped_term_fails_in_the_pin_file(self):
        patterns = [(1, True, check.term_regex(self.WORD))]
        self.assertEqual(check.hits_in("runtime/upstream.txt", "# " + self.WORD, patterns,
                                       ["runtime/customer/"]), [(1, 1)])
        self.assertEqual(check.hits_in("runtime/customer/x.md", "# " + self.WORD, patterns,
                                       ["runtime/customer/"]), [])
        self.assertEqual(check.hits_in("runtime/customer-two/x.md", "# " + self.WORD, patterns,
                                       ["runtime/customer/"]), [(1, 1)])

    def test_a_scoped_term_fails_where_the_pin_no_longer_matches(self):
        path = os.path.join(self.tmp.name, "upstream.txt")
        with open(path, "w", encoding="utf-8") as f:
            f.write("[runtime/customer]\nrepo = r\ncommit = %s\ntree = %s\nbranch = main\n" % ("0" * 40, "1" * 40))
        with mock.patch.object(check, "UPSTREAM", path):
            self.run_quietly(check.check_private, self.terms_file("[not runtime]\n" + self.WORD + "\n"), None)
        self.assertTrue(check.failures)
        self.assertTrue(all(f.startswith("runtime/customer/") for f in check.failures))

    def test_without_a_pin_file_a_scoped_term_is_exempt_nowhere(self):
        missing = os.path.join(self.tmp.name, "no-such-upstream.txt")
        with mock.patch.object(check, "UPSTREAM", missing):
            out = self.run_quietly(check.check_private, self.terms_file("[not runtime]\n" + self.WORD + "\n"), None)
        self.assertTrue(check.failures)
        self.assertTrue(all(f.startswith("runtime/customer/") for f in check.failures))
        self.assertNotIn("exempt only in runtime/", out)

    def test_a_term_in_a_file_name_fails(self):
        rel = self.plant(self.WORD + "-notes.md", "nothing here\n")
        terms = self.terms_file(self.WORD + "\n")
        self.run_quietly(check.check_private, terms, None)
        self.assertIn(rel + ":(file name): private term #1 of " + terms, check.failures)

    def test_none_skips_the_scan(self):
        out = self.run_quietly(check.check_private, None, None)
        self.assertIn("skipped", out)
        self.assertEqual(check.failures + check.warnings, [])


CUSTOMER_COMMIT = "ad8a0501e3ec71523e7c69a2bec447da1af43f4a"
CUSTOMER_BRANCH = "scrub-example-names"
# The real upstream read, kept before Pin patches it out.
REAL_UPSTREAM_TREE = check.upstream_tree
REAL_UPSTREAM_REACHABLE = check.upstream_reachable


class Pin(Base):
    """The pin, with the upstream read replaced: no test reaches the network."""

    def setUp(self):
        super().setUp()
        self.upstream = mock.Mock(return_value=(CUSTOMER_TREE, None, True))
        patcher = mock.patch.object(check, "upstream_tree", self.upstream)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.reachable = mock.Mock(return_value=("ahead", None, True))
        patcher = mock.patch.object(check, "upstream_reachable", self.reachable)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(setattr, check, "OFFLINE", check.OFFLINE)
        check.OFFLINE = False

    def pins(self, text):
        path = os.path.join(self.tmp.name, "upstream.txt")
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        old, check.UPSTREAM = check.UPSTREAM, path
        self.addCleanup(setattr, check, "UPSTREAM", old)

    def check_without(self, ci):
        env = {k: v for k, v in os.environ.items() if k != "CI"}
        if ci:
            env["CI"] = "true"
        with mock.patch.dict(os.environ, env, clear=True):
            return self.run_quietly(check.check_upstream)

    def test_the_repo_pin_holds(self):
        out = self.run_quietly(check.check_upstream)
        self.assertEqual(check.failures + check.warnings, [])
        self.upstream.assert_called_once_with("https://github.com/janwilmake/customer-watch",
                                              CUSTOMER_COMMIT)
        self.assertIn("upstream, the commit ad8a050 has that tree", out)
        self.reachable.assert_called_once_with("https://github.com/janwilmake/customer-watch",
                                               CUSTOMER_COMMIT, CUSTOMER_BRANCH)
        self.assertIn("upstream, the commit ad8a050 is on the branch %s (ahead)" % CUSTOMER_BRANCH, out)

    def test_a_wrong_tree_fails(self):
        self.pins("[runtime/customer]\nrepo = https://example.invalid/r\ncommit = %s\ntree = %s\nbranch = main\n"
                  % ("0" * 40, "1" * 40))
        self.run_quietly(check.check_upstream)
        self.assertTrue(any("not the pinned" in f for f in check.failures))

    def test_a_pin_without_a_tree_fails(self):
        self.pins("[runtime/customer]\nrepo = https://example.invalid/r\ncommit = %s\nbranch = main\n" % ("0" * 40))
        self.run_quietly(check.check_upstream)
        self.assertTrue(check.failures)

    def test_a_pin_without_a_branch_or_with_a_bad_one_fails(self):
        base = "[runtime/customer]\nrepo = https://github.com/o/r\ncommit = %s\ntree = %s\n" % ("2" * 40, CUSTOMER_TREE)
        for extra in ("", "branch = a..b?\n", "branch = /x\n"):
            del check.failures[:]
            self.pins(base + extra)
            self.run_quietly(check.check_upstream)
            self.assertTrue(any("branch" in f for f in check.failures), msg=extra)

    def test_an_empty_or_malformed_pin_file_fails(self):
        for text in ("", "# only a comment\n", "repo = x\n", "[runtime/customer]\nrepo x\n",
                     "[runtime/customer]\nrepo = r\ncommit = abc\ntree = %s\n" % CUSTOMER_TREE):
            del check.failures[:]
            self.pins(text)
            self.run_quietly(check.check_upstream)
            self.assertTrue(check.failures, msg=text)

    def test_no_pin_file_means_no_pinned_runtime_and_passes(self):
        with mock.patch.object(check, "UPSTREAM", os.path.join(self.tmp.name, "absent.txt")):
            out = self.run_quietly(check.check_upstream)
        self.assertEqual(check.failures + check.warnings, [])
        self.assertIn("no runtime is pinned", out)

    def test_an_upstream_commit_with_another_tree_fails(self):
        self.upstream.return_value = ("3" * 40, None, True)
        self.check_without(ci=False)
        self.assertEqual(len(check.failures), 1)
        self.assertIn("upstream, the commit ad8a050 has tree 3333", check.failures[0])

    def test_an_upstream_without_the_commit_fails(self):
        self.pins("[runtime/customer]\nrepo = https://github.com/o/r\ncommit = %s\ntree = %s\nbranch = main\n"
                  % ("2" * 40, CUSTOMER_TREE))
        self.upstream.return_value = (None, "https://github.com/o/r has no commit 2222 (HTTP 404)", True)
        self.check_without(ci=False)
        self.assertEqual(len(check.failures), 1)
        self.assertIn("has no commit", check.failures[0])

    def test_an_unreachable_upstream_fails_in_ci(self):
        self.upstream.return_value = (None, "cannot read it: timed out", False)
        self.check_without(ci=True)
        self.assertEqual(len(check.failures), 1)
        self.assertIn("cannot read", check.failures[0])

    def test_an_unreachable_upstream_warns_elsewhere(self):
        self.upstream.return_value = (None, "cannot read it: timed out", False)
        self.check_without(ci=False)
        self.assertEqual(check.failures, [])
        self.assertTrue(any("cannot read" in w for w in check.warnings))

    def test_offline_reads_no_upstream(self):
        check.OFFLINE = True
        out = self.run_quietly(check.check_upstream)
        self.upstream.assert_not_called()
        self.assertEqual(check.failures, [])
        self.assertIn("--offline", out)

    def test_upstream_tree_reads_the_tree_of_a_github_commit(self):
        answer = mock.MagicMock()
        answer.__enter__.return_value.read.return_value = (
            b'{"sha": "%s", "tree": {"sha": "%s"}}' % (CUSTOMER_COMMIT.encode(), CUSTOMER_TREE.encode()))
        with mock.patch.object(check.urllib.request, "urlopen", return_value=answer) as urlopen:
            got = REAL_UPSTREAM_TREE("https://github.com/o/r", CUSTOMER_COMMIT)
        self.assertEqual(got, (CUSTOMER_TREE, None, True))
        self.assertEqual(urlopen.call_args[0][0].full_url,
                         "https://api.github.com/repos/o/r/git/commits/" + CUSTOMER_COMMIT)

    def test_upstream_tree_tells_a_missing_commit_from_no_network(self):
        missing = check.urllib.error.HTTPError("u", 404, "Not Found", {}, None)
        with mock.patch.object(check.urllib.request, "urlopen", side_effect=missing):
            tree, problem, reached = REAL_UPSTREAM_TREE("https://github.com/o/r", "2" * 40)
        self.assertEqual((tree, reached), (None, True))
        with mock.patch.object(check.urllib.request, "urlopen", side_effect=OSError("no route")):
            tree, problem, reached = REAL_UPSTREAM_TREE("https://github.com/o/r", "2" * 40)
        self.assertEqual((tree, reached), (None, False))
        self.assertEqual(REAL_UPSTREAM_TREE("https://example.invalid/r", "2" * 40)[2], False)

    def test_a_pinned_commit_in_this_clone_with_another_tree_fails(self):
        # A throwaway repo in the temporary folder: HEAD holds runtime/x, and a
        # second commit in it has another tree (HEAD's root tree).
        repo = os.path.join(self.tmp.name, "repo")
        os.makedirs(os.path.join(repo, "runtime", "x"))
        with open(os.path.join(repo, "runtime", "x", "a.txt"), "w") as f:
            f.write("a\n")
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
                   GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")

        def g(*args):
            return subprocess.run(["git", "-C", repo] + list(args), env=env, check=True,
                                  stdout=subprocess.PIPE).stdout.decode().strip()
        g("init", "-q")
        g("add", "-A")
        g("commit", "-q", "-m", "base")
        tree = g("rev-parse", "HEAD:runtime/x")
        other = g("commit-tree", g("rev-parse", "HEAD^{tree}"), "-m", "another tree")
        self.pins("[runtime/x]\nrepo = r\ncommit = %s\ntree = %s\nbranch = main\n" % (other, tree))
        self.upstream.return_value = (tree, None, True)
        with mock.patch.object(check, "ROOT", repo):
            self.run_quietly(check.check_upstream)
        self.assertEqual(len(check.failures), 1)
        self.assertIn("in this clone, not the pinned", check.failures[0])

    def test_a_commit_this_clone_lacks_is_read_upstream(self):
        self.pins("[runtime/customer]\nrepo = https://github.com/o/r\ncommit = %s\ntree = %s\nbranch = main\n"
                  % ("2" * 40, CUSTOMER_TREE))
        out = self.check_without(ci=True)
        self.assertEqual(check.failures + check.warnings, [])
        self.assertNotIn("in this clone", out)
        self.assertIn("upstream, the commit 2222222 has that tree", out)

    # The pinned commit is on the pinned branch (review A, 7), through a stub.
    def test_a_commit_on_the_branch_passes_ahead_or_identical(self):
        for status in ("ahead", "identical"):
            del check.failures[:]
            self.reachable.return_value = (status, None, True)
            out = self.check_without(ci=True)
            self.assertEqual(check.failures + check.warnings, [], msg=status)
            self.assertIn("is on the branch %s (%s)" % (CUSTOMER_BRANCH, status), out)

    def test_a_commit_not_on_the_branch_fails(self):
        for status in ("behind", "diverged"):
            del check.failures[:]
            self.reachable.return_value = (status, None, True)
            self.check_without(ci=False)
            self.assertEqual(len(check.failures), 1, msg=status)
            self.assertIn("is not on the branch %s: the compare says %s" % (CUSTOMER_BRANCH, status),
                          check.failures[0])

    def test_a_branch_upstream_does_not_have_fails(self):
        self.reachable.return_value = (None, "o/r cannot compare ad8a050 with the branch x (HTTP 404)", True)
        self.check_without(ci=False)
        self.assertEqual(len(check.failures), 1)
        self.assertIn("cannot compare", check.failures[0])

    def test_an_unreachable_compare_fails_in_ci_and_warns_elsewhere(self):
        self.reachable.return_value = (None, "cannot read it: timed out", False)
        self.check_without(ci=True)
        self.assertEqual(len(check.failures), 1)
        del check.failures[:]
        self.check_without(ci=False)
        self.assertEqual(check.failures, [])
        self.assertTrue(any("was not checked" in w for w in check.warnings))

    def test_offline_reads_no_compare(self):
        check.OFFLINE = True
        self.run_quietly(check.check_upstream)
        self.reachable.assert_not_called()

    def test_upstream_reachable_reads_the_compare_of_the_commit_with_the_branch(self):
        answer = mock.MagicMock()
        answer.__enter__.return_value.read.return_value = b'{"status": "ahead", "ahead_by": 2}'
        with mock.patch.object(check.urllib.request, "urlopen", return_value=answer) as urlopen:
            got = REAL_UPSTREAM_REACHABLE("https://github.com/o/r", CUSTOMER_COMMIT, "feat/x")
        self.assertEqual(got, ("ahead", None, True))
        self.assertEqual(urlopen.call_args[0][0].full_url,
                         "https://api.github.com/repos/o/r/compare/%s...feat/x" % CUSTOMER_COMMIT)
        missing = check.urllib.error.HTTPError("u", 404, "Not Found", {}, None)
        with mock.patch.object(check.urllib.request, "urlopen", side_effect=missing):
            status, problem, reached = REAL_UPSTREAM_REACHABLE("https://github.com/o/r", CUSTOMER_COMMIT, "gone")
        self.assertEqual((status, reached), (None, True))
        with mock.patch.object(check.urllib.request, "urlopen", side_effect=OSError("no route")):
            self.assertEqual(REAL_UPSTREAM_REACHABLE("https://github.com/o/r", CUSTOMER_COMMIT, "main")[2], False)


class OldHits(unittest.TestCase):
    """In a file the branch changes, only the hits on lines base holds are old."""

    def at_base(self, text, found, base_text):
        shown = mock.Mock(returncode=0, stdout=base_text)
        with mock.patch.object(check, "git", return_value=shown):
            return check.old_hits("origin/main", "x.md", text, found)

    def test_a_line_base_holds_is_old_and_a_new_one_is_not(self):
        text = "a\nsee W here\nnew W line\n"
        self.assertEqual(self.at_base(text, [(2, 1), (3, 1)], b"a\nsee W here\n"), [(2, 1)])

    def test_a_copy_of_an_old_line_is_new(self):
        text = "see W here\nsee W here\n"
        self.assertEqual(self.at_base(text, [(1, 1), (2, 1)], b"see W here\n"), [(1, 1)])

    def test_every_term_on_an_old_line_is_old(self):
        self.assertEqual(self.at_base("W and V\n", [(1, 1), (1, 2)], b"W and V\n"), [(1, 1), (1, 2)])

    def test_a_file_name_base_has_is_old(self):
        self.assertEqual(self.at_base("nothing\n", [(0, 1)], b"nothing\n"), [(0, 1)])

    def test_a_file_base_lacks_has_no_old_hit(self):
        with mock.patch.object(check, "git", return_value=mock.Mock(returncode=128, stdout=b"")):
            self.assertEqual(check.old_hits("origin/main", "x.md", "W\n", [(0, 1), (1, 1)]), [])
        self.assertEqual(check.old_hits(None, "x.md", "W\n", [(1, 1)]), [])


if __name__ == "__main__":
    unittest.main()
