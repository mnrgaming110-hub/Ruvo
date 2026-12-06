import unittest

from app.services.menu_importer import parse_menu_text


class MenuImporterTests(unittest.TestCase):
    def test_parses_multilingual_and_multi_portion_menu(self):
        raw = """
        === KOTTU ===
        * Chicken Kottu Normal 850 / Full 1100
        • චිකන් කොත්තු - Rs. 950/-
        • சிக்கன் பிரியாணி 1,250
        Egg Hopper - 120
        Parotta with Chicken Curry Rs. 550
        """
        items = parse_menu_text(raw)
        self.assertEqual(len(items), 6)
        self.assertEqual(items[0]["category"], "Kottu")
        self.assertEqual(items[0]["portion"], "Normal")
        self.assertEqual(items[0]["price"], 850)
        self.assertTrue(items[0]["photo"].startswith(("/static/dishes/", "https://")))

        self.assertEqual(items[1]["category"], "Kottu")
        self.assertEqual(items[1]["portion"], "Full")
        self.assertEqual(items[1]["price"], 1100)

        # Sinhala kottu auto-categorized to Kottu with photo
        self.assertEqual(items[2]["category"], "Kottu")
        self.assertEqual(items[2]["price"], 950)
        self.assertTrue(items[2]["photo"].startswith(("/static/dishes/", "https://")))

        # Tamil biryani auto-categorized to Biryani with photo
        self.assertEqual(items[3]["category"], "Biryani")
        self.assertEqual(items[3]["price"], 1250)
        self.assertTrue(items[3]["photo"].startswith(("/static/dishes/", "https://")))

        # Egg Hopper auto-categorized to Hoppers
        self.assertEqual(items[4]["category"], "Hoppers")
        self.assertEqual(items[4]["price"], 120)

        # Parotta auto-categorized to Parotta & Curry
        self.assertEqual(items[5]["category"], "Parotta & Curry")
        self.assertEqual(items[5]["price"], 550)


if __name__ == "__main__":
    unittest.main()
