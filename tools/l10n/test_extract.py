"""Tests for extract.py. Run: python3 -m unittest tools/l10n/test_extract.py

main() runs against a temporary Sources tree; the real catalogs are never touched.
"""
import contextlib
import importlib.util
import io
import json
import os
import tempfile
import unittest

_spec = importlib.util.spec_from_file_location("extract", os.path.join(os.path.dirname(os.path.abspath(__file__)), "extract.py"))
extract = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(extract)


class KeyOf(unittest.TestCase):
    def test_copy_is_kept(self):
        for lit in ("Done", "Going", "3 friends", "Can't connect"):
            self.assertEqual(extract.key_of(lit), lit)

    def test_non_copy_is_dropped(self):
        for lit in ("", "42", "—", "https://waypoints.app", "http://x", "waypoints://debug/map", "mailto:hi@x",
                    "map.marker", "settings.privacy_level"):
            self.assertIsNone(extract.key_of(lit), lit)

    def test_lowercase_word_without_dot_is_copy(self):
        self.assertEqual(extract.key_of("going"), "going")


class Unescape(unittest.TestCase):
    def test_escapes(self):
        self.assertEqual(extract.unescape(r'Say \"hi\"'), 'Say "hi"')
        self.assertEqual(extract.unescape(r"Line one\nLine two"), "Line one\nLine two")
        self.assertEqual(extract.unescape(r"a\tb"), "a\tb")
        self.assertEqual(extract.unescape(r"C:\\new"), "C:\\new")  # an escaped backslash, then n: not a newline
        self.assertEqual(extract.unescape("plain"), "plain")


class KeyVariants(unittest.TestCase):
    def test_no_interpolation(self):
        self.assertEqual(extract.key_variants("Done"), {"Done"})

    def test_one_interpolation_gives_every_specifier(self):
        self.assertEqual(extract.key_variants(r"\(count) friends nearby"),
                         {"%@ friends nearby", "%lld friends nearby", "%f friends nearby"})

    def test_two_interpolations_give_every_combination(self):
        keys = extract.key_variants(r"\(name) is \(miles) mi away")
        self.assertEqual(len(keys), 9)
        self.assertIn("%@ is %f mi away", keys)
        self.assertIn("%lld is %@ mi away", keys)
        self.assertIn("%lld is %lld mi away", keys)

    def test_three_interpolations(self):
        self.assertEqual(len(extract.key_variants(r"\(a) \(b) \(c)")), 27)

    def test_nested_parentheses(self):
        keys = extract.key_variants(r"\(Set(list.map(\.id)).count) cars")
        self.assertEqual(keys, {"%@ cars", "%lld cars", "%f cars"})

    def test_beyond_budget_falls_back_to_uniform_types(self):
        self.assertEqual(extract.key_variants(r"\(a)\(b)\(c)\(d)"), {"%@%@%@%@", "%lld%lld%lld%lld", "%f%f%f%f"})

    def test_escapes_are_resolved(self):
        self.assertEqual(extract.key_variants(r'\"\(name)\"\nsaid hi'),
                         {'"%@"\nsaid hi', '"%lld"\nsaid hi', '"%f"\nsaid hi'})


class KeysIn(unittest.TestCase):
    def keys(self, swift):
        return extract.keys_in(swift)

    def test_text_and_components(self):
        swift = '''
        Text("Garage")
        PrimaryButton("Start convoy") { }
        EmptyState( "No meets yet", systemImage: "car")
        Toggle("Ghost mode", isOn: $x)
        Label("Share", systemImage: "square.and.arrow.up")
        '''
        self.assertTrue({"Garage", "Start convoy", "No meets yet", "Ghost mode", "Share"} <= self.keys(swift))

    def test_typed_keys_for_interpolation(self):
        keys = self.keys(r'Text("\(n) waiting", bundle: .module)')
        self.assertEqual(keys, {"%@ waiting", "%lld waiting", "%f waiting"})

    def test_localized_and_key_forms(self):
        swift = r'''
        let a = String(localized: "Saved", bundle: .module)
        let b = LocalizedStringKey("Not now")
        .navigationTitle("Settings")
        .accessibilityLabel("Close")
        .alert("Leave convoy?", isPresented: $p)
        Sheet(title: "Pick a car", placeholder: "Search")
        '''
        self.assertTrue({"Saved", "Not now", "Settings", "Close", "Leave convoy?", "Pick a car", "Search"} <= self.keys(swift))

    def test_ternary_switch_and_assignment_take_sentence_case_only(self):
        swift = '''
        let t = on ? "Visible" : "Hidden"
        let mode = on ? "precise" : "approx"
        title = "Welcome back"
        id = "map"
        case .a: "Friends only"
        '''
        keys = self.keys(swift)
        self.assertTrue({"Visible", "Hidden", "Welcome back", "Friends only"} <= keys)
        self.assertFalse({"precise", "approx", "map"} & keys)

    def test_tuple_literals(self):
        swift = 'SegmentedSwitch(options: [(0, "Going"), (1, "Maybe"), (2, "id_x")], selection: $s)'
        keys = self.keys(swift)
        self.assertTrue({"Going", "Maybe"} <= keys)
        self.assertNotIn("id_x", keys)

    def test_typed_tuple_with_interpolation(self):
        self.assertEqual(self.keys(r'options: [(0, "Within \(km) km")]'),
                         {"Within %@ km", "Within %lld km", "Within %f km"})

    def test_urls_symbols_and_plain_identifiers_are_skipped(self):
        swift = '''
        Link("https://waypoints.app/terms", destination: u)
        Image(systemName: "car.fill")
        let path = foo("map.marker")
        '''
        self.assertEqual(self.keys(swift), set())

    def test_over_inclusion_is_harmless(self):
        # The patterns cannot see types, so a sentence-case literal after "(" or ": " is taken
        # even when it is not copy. An extra catalog key costs nothing; a missing one shows English.
        self.assertEqual(self.keys('Text(verbatim: "Raw")\nlet x = foo("Bar")'), {"Raw", "Bar"})

    def test_escaped_quote_in_literal(self):
        self.assertEqual(self.keys(r'Text("Say \"go\"")'), {'Say "go"'})


class ApplyBundle(unittest.TestCase):
    def test_text_and_string_localized_gain_bundle(self):
        src = 'Text("Garage")\nlet s = String(localized: "Saved")\n'
        self.assertEqual(extract.apply_bundle(src),
                         'Text("Garage", bundle: .module)\nlet s = String(localized: "Saved", bundle: .module)\n')

    def test_already_bundled_and_other_arguments_untouched(self):
        src = 'Text("Garage", bundle: .module)\nText("x \\(n)", tableName: "T")\nText(name)\n'
        self.assertEqual(extract.apply_bundle(src), src)

    def test_string_contexts(self):
        src = ('        errorMessage = "Could not save"\n'
               '        self.notice = "Saved"\n'
               '    static let title = "Garage"\n'
               '        case .denied: "Location is off"\n'
               '        name(fallback: "Unknown driver")\n'
               '        id = "Garage"\n')
        out = extract.apply_bundle(src)
        for want in ('errorMessage = String(localized: "Could not save", bundle: .module)',
                     'self.notice = String(localized: "Saved", bundle: .module)',
                     'static let title = String(localized: "Garage", bundle: .module)',
                     'case .denied: String(localized: "Location is off", bundle: .module)',
                     'fallback: String(localized: "Unknown driver", bundle: .module)'):
            self.assertIn(want, out)
        self.assertIn('id = "Garage"\n', out)  # not a string context

    def test_lowercase_literal_not_wrapped(self):
        src = '        errorMessage = "e_code"\n'
        self.assertEqual(extract.apply_bundle(src), src)

    def test_idempotent(self):
        src = 'Text("A")\n        errorMessage = "Broke"\n'
        once = extract.apply_bundle(src)
        self.assertEqual(extract.apply_bundle(once), once)


class Main(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = os.path.join(self.tmp.name, "Sources")
        self.app = os.path.join(self.tmp.name, "App", "Localizable.xcstrings")
        os.makedirs(os.path.dirname(self.app))
        self.saved = extract.ROOT, extract.APP_CATALOG
        extract.ROOT, extract.APP_CATALOG = self.root, self.app

    def tearDown(self):
        extract.ROOT, extract.APP_CATALOG = self.saved
        self.tmp.cleanup()

    def write(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return path

    def catalog(self, module):
        with open(os.path.join(self.root, module, "Resources", "Localizable.xcstrings"), encoding="utf-8") as f:
            return json.load(f)

    def run_main(self, *args):
        argv = extract.sys.argv
        extract.sys.argv = ["extract.py", *args]
        out, err = io.StringIO(), io.StringIO()
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                extract.main()
        finally:
            extract.sys.argv = argv
        return out.getvalue(), err.getvalue()

    def test_catalogs_union_translations_and_apply(self):
        es = {"localizations": {"es": {"stringUnit": {"state": "translated", "value": "Garaje"}}}}
        fr = {"localizations": {"fr": {"stringUnit": {"state": "translated", "value": "Garage FR"}}}}
        self.write("Alpha/View.swift", 'Text("Garage")\nText("Old")\n')
        self.write("Alpha/Resources/Localizable.xcstrings", json.dumps(
            {"sourceLanguage": "en", "version": "1.0", "strings": {"Garage": es, "Gone": es}}))
        self.write("Beta/View.swift", 'Text("Garage")\nText("\\(n) cars")\n')
        self.write("Beta/Resources/Localizable.xcstrings", json.dumps(
            {"sourceLanguage": "en", "version": "1.0", "strings": {"Garage": fr}}))
        self.write("Core/Preview/Fixtures.swift", 'Text("Preview only")\n')
        self.write("Gamma/Empty.swift", "let x = 1\n")
        self.write("Alpha/notes.txt", 'Text("Not Swift")\n')
        os.makedirs(os.path.join(self.root, "Delta"))
        with open(os.path.join(self.root, "README"), "w") as f:
            f.write("not a module")

        out, err = self.run_main("--apply")

        alpha = self.catalog("Alpha")["strings"]
        self.assertEqual(sorted(alpha), ["Garage", "Old"])          # "Gone" is no longer in source
        self.assertEqual(alpha["Garage"], es)                       # translation survives
        self.assertEqual(alpha["Old"], {"extractionState": "manual"})
        beta = self.catalog("Beta")["strings"]
        self.assertEqual(sorted(beta), ["%@ cars", "%f cars", "%lld cars", "Garage"])
        for module in ("Core", "Gamma", "Delta"):
            self.assertFalse(os.path.exists(os.path.join(self.root, module, "Resources")), module)

        with open(self.app, encoding="utf-8") as f:
            union = json.load(f)["strings"]
        self.assertEqual(sorted(union), ["%@ cars", "%f cars", "%lld cars", "Garage", "Old"])
        self.assertEqual(union["Garage"], es)                       # first module wins
        self.assertIn("conflict: 'Garage'", err)
        self.assertIn("App (union)", out)

        with open(os.path.join(self.root, "Alpha/View.swift"), encoding="utf-8") as f:
            self.assertEqual(f.read(), 'Text("Garage", bundle: .module)\nText("Old", bundle: .module)\n')
        with open(os.path.join(self.root, "Core/Preview/Fixtures.swift"), encoding="utf-8") as f:
            self.assertEqual(f.read(), 'Text("Preview only")\n')    # skipped paths are never rewritten

    def test_untranslated_union_takes_a_later_translation(self):
        es = {"localizations": {"es": {"stringUnit": {"state": "translated", "value": "Listo"}}}}
        self.write("Alpha/View.swift", 'Text("Done")\n')
        self.write("Beta/View.swift", 'Text("Done")\n')
        self.write("Beta/Resources/Localizable.xcstrings", json.dumps({"strings": {"Done": es}}))
        _, err = self.run_main()
        with open(self.app, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["strings"]["Done"], es)
        self.assertEqual(err, "")
        with open(os.path.join(self.root, "Alpha/View.swift"), encoding="utf-8") as f:
            self.assertEqual(f.read(), 'Text("Done")\n')            # without --apply sources are untouched


if __name__ == "__main__":
    unittest.main()
