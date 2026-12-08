import unittest

from policy import pet_policy


class Route(unittest.TestCase):
    def test_best_type_or_none(self):
        high, low = pet_policy.TYPES[0], dict.fromkeys(pet_policy.TYPES, 0.0)
        self.assertEqual(pet_policy.route({"answers": {**low, high: 1.0}}), high)
        if pet_policy.NONE_MIN > 0:
            self.assertEqual(pet_policy.route({"answers": low}), "none")
