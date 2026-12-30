"""Boundary and arithmetic tests. Run with python -m unittest discover -s tests."""
import unittest
import numpy as np

from model.events import edges, encode, synthetic
from model.fixed import Network, quantize, roots, wrap
from tools.inputs import WEIGHTS, verify


class HostTests(unittest.TestCase):
    def test_fixed_point(self):
        np.testing.assert_array_equal(quantize([-32, -0.0001, 0.5, 32]), [-32768, -1, 512, -32768])
        np.testing.assert_array_equal(wrap(np.array([65535, 65536])), [-1, 0])
        np.testing.assert_array_equal(roots(np.array([1, 4, 1024])), [32, 64, 1024])

    def test_radius_and_ordinary_phi(self):
        points = np.array([[0, 0], [409, 0], [-410, 0], [0, -3200], [0, 3200]])
        np.testing.assert_array_equal(edges(points), [[0, 1], [1, 0]])

    def test_admission_precedes_packing(self):
        x = np.zeros((56, 8), dtype=np.float32)
        self.assertEqual(encode(x[:55])[0].edges.shape, (2970, 2))
        self.assertEqual(encode(x)[1], "edges")
        x[0, 1] = 512
        self.assertEqual(encode(x)[1], "both")
        self.assertEqual(encode(x[:1])[1], "momentum")
        x[0, 1] = -512
        self.assertEqual(encode(x[:1])[1], "")
        self.assertEqual(encode(x[:0])[1], "nodes")
        self.assertEqual(encode(np.zeros((401, 8)))[1], "nodes")

    def test_embedding_indices(self):
        x = np.zeros((3, 8), dtype=np.float32)
        x[:, 6:] = [[0, -1], [-45, 0], [65, 1]]
        np.testing.assert_array_equal(encode(x)[0].indices, [0, 12, 20])
        x[0, 6] = 8
        with self.assertRaises(ValueError):
            encode(x)


class ProjectionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        verify()
        cls.net = Network(WEIGHTS)

    def test_wide_aggregation_including_isolates(self):
        rng = np.random.default_rng(7)
        h = rng.integers(-32768, 32768, (7, 32), dtype=np.int64)
        h[0:2, 0] = [-32768, 32767]
        graph = np.array([[0, 1], [1, 0], [5, 1], [2, 1], [2, 3], [2, 3], [4, 5]])
        for layer in (0, 1):
            projected = self.net.messages(h, graph, layer, "projection")
            direct = self.net.messages(h, graph, layer, "direct")
            np.testing.assert_array_equal(projected, direct)
            np.testing.assert_array_equal(projected[6], 0)

    def test_paired_products(self):
        rng = np.random.default_rng(19)
        x = rng.integers(-32768, 32768, (8, 32), dtype=np.int64)
        for layer in (0, 1):
            weights, _ = self.net.matrix(f"conv_continuous_{layer}_0_nn_0")
            centre, neighbour = np.split(weights, 2, axis=1)
            w = np.vstack([centre - neighbour, neighbour])
            a, b = x[:, None, ::2], x[:, None, 1::2]
            u, v = w[:, ::2], w[:, 1::2]
            products = (a + v) * (b + u) - a * b - u * v
            np.testing.assert_array_equal(products.sum(axis=2), x @ w.T)

    def test_weight_and_met_codes(self):
        for x in synthetic():
            graph, error = encode(x)
            self.assertFalse(error)
            w, _ = graph.predict(self.net)
            np.testing.assert_array_equal(w, graph.predict(self.net, "direct")[0])
            self.assertTrue(np.all((0 <= w) & (w <= 1024)))
            self.assertTrue(np.all(np.abs(w @ graph.momentum) < 2**47))


if __name__ == "__main__":
    unittest.main()
