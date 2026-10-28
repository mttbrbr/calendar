import unittest
from generate import future_rule, offset


class FutureRulesTest(unittest.TestCase):
    def test_posix_offset_has_opposite_utc_sign(self):
        self.assertEqual(future_rule('IST-5:30')['s'], ['IST', 19800])
        self.assertEqual(future_rule('EST5')['s'], ['EST', -18000])

    def test_dst_default_is_one_hour_east_of_standard(self):
        rule = future_rule('EST5EDT,M3.2.0,M11.1.0')
        self.assertEqual(rule['d'], ['EDT', -14400])
        self.assertEqual(rule['a'], [3, 2, 0, 7200])

    def test_extended_times_are_preserved_instead_of_wrapped(self):
        self.assertEqual(future_rule('IST-2IDT,M3.4.4/26,M10.5.0')['a'], [3, 4, 4, 93600])
        self.assertEqual(future_rule('<-02>2<-01>,M3.5.0/-1,M10.5.0/0')['a'][3], -3600)
        self.assertEqual(future_rule('EET-2EEST,M3.4.4/50,M10.4.4/50')['b'][3], 180000)

    def test_new_or_invalid_rule_grammar_requires_an_explicit_update(self):
        for text in ['EST5EDT', 'EST5EDT,J60,J300', 'EST5EDT,M13.1.0,M10.1.0',
                     'EST5EDT,M3.2.0/168,M11.1.0']:
            with self.assertRaises(ValueError):
                future_rule(text)

    def test_clock_components_are_not_normalized(self):
        self.assertEqual(offset('-3:30:15'), -12615)
        with self.assertRaises(ValueError):
            offset('3:60')


if __name__ == '__main__':
    unittest.main()
