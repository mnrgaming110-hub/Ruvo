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

    def test_paste_defers_static_fallback_so_online_photo_search_runs_first(self):
        from unittest.mock import patch
        from app.services.photo_search import fill_missing_photos_online

        # Brand-new dishes not in DB catalog should stay empty when allow_static_fallback=False
        # so fill_missing_photos_online() can fetch exact Pixabay/Wikipedia photos first.
        raw = "Mutton Biriyani 1450\nCheese Shawarma 850\n"
        parsed = parse_menu_text(raw, db_photo_catalog=[], allow_static_fallback=False)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0]["photo"], "")
        self.assertEqual(parsed[1]["photo"], "")

        with patch(
            "app.services.photo_search.search_food_photo_online",
            side_effect=lambda q: f"https://cdn.pixabay.com/{q.replace(' ', '_')}.jpg",
        ):
            fill_missing_photos_online(parsed)

        self.assertEqual(parsed[0]["photo"], "https://cdn.pixabay.com/mutton_biriyani.jpg")
        self.assertEqual(parsed[1]["photo"], "https://cdn.pixabay.com/cheese_shawarma.jpg")

    def test_fill_missing_photos_online_handles_up_to_32_unique_dishes(self):
        from unittest.mock import patch
        from app.services.photo_search import fill_missing_photos_online

        items = [{"dish": f"Special Dish {i}", "photo": ""} for i in range(25)]
        with patch(
            "app.services.photo_search.search_food_photo_online",
            side_effect=lambda q: f"https://cdn.pixabay.com/{q.replace(' ', '_')}.jpg",
        ):
            fill_missing_photos_online(items)

        resolved = [it for it in items if it["photo"].startswith("https://cdn.pixabay.com/")]
        self.assertEqual(len(resolved), 25)


if __name__ == "__main__":
    unittest.main()
