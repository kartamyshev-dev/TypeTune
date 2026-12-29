import unittest

from metrics import additions, measure


class SignMetrics(unittest.TestCase):
    def test_positions_refer_to_original_text_in_utf16(self):
        self.assertEqual(additions("🙂 Hi Sam", "🙂 Hi, Sam?"), {(5, ","), (9, "?")})

    def test_rejects_rewrites_and_extra_punctuation(self):
        for result in ["Hi Pam", "Hi,Sam", "Hi  Sam", "Hi,, Sam", "Hi S,am", "Hi Sam!", "Hi Sam??"]:
            with self.subTest(result=result), self.assertRaises(ValueError):
                additions("Hi Sam", result)
        with self.assertRaises(ValueError):
            additions("Hi, Sam.", "Hi Sam.")

    def test_wrong_sign_is_one_miss_and_one_false_positive(self):
        examples = [{"id": "sample", "text": "Hi Sam", "expected": "Hi, Sam."}]
        results = [{"id": "sample", "actual": "Hi, Sam?"}]
        report = measure(examples, results, "actual")
        self.assertEqual((report["tp"], report["fp"], report["fn"], report["f1"]), (1, 1, 1, 0.5))

    def test_no_credit_for_skipped_rows(self):
        with self.assertRaises(ValueError):
            measure([{"id": "missing", "text": "Hi Sam", "expected": "Hi, Sam."}], [], "actual")


if __name__ == "__main__":
    unittest.main()
