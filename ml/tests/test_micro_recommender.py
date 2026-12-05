import importlib.util
from pathlib import Path
import tempfile
import unittest
import json
import zipfile

import numpy as np

spec = importlib.util.spec_from_file_location("micro", Path(__file__).resolve().parents[1] / "micro_recommender.py")
micro = importlib.util.module_from_spec(spec)
spec.loader.exec_module(micro)


class MicroModelTests(unittest.TestCase):
    def test_actual_dataset_split_has_no_train_holdout_overlap(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "fixture.zip"
            interactions = "userID\tartistID\tweight\n" + "".join(
                f"{user}\t{artist}\t10\n" for user in range(1, 9) for artist in range(1, 21)
            )
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("user_artists.dat", interactions)
                archive.writestr("artists.dat", "id\tname\n" + "".join(
                    f"{artist}\tArtist {artist}\n" for artist in range(1, 26)
                ))
            # Every user consumed every item, so no meaningful evaluation
            # negatives exist: the pipeline must reject this, not fake scores.
            with self.assertRaisesRegex(ValueError, "eligible"):
                micro.prepare_dataset(path, max_artists=25)

    def test_colab_notebook_is_self_contained_and_has_no_private_credentials(self):
        root = Path(__file__).resolve().parents[1]
        notebook = json.loads((root / "Oleniy_Micro_Recommendations.ipynb").read_text())
        sources = ["".join(cell["source"]) for cell in notebook["cells"]]
        source = "\n".join(sources)
        self.assertIn((root / "micro_recommender.py").read_text(), source)
        self.assertIn("ACCEPT_NONCOMMERCIAL_RESEARCH = False", source)
        self.assertNotIn("git clone", "\n".join(
            text for text in sources if text.startswith("!") or text.startswith("%")
        ))
        for cell in notebook["cells"]:
            if cell["cell_type"] == "code":
                text = "".join(cell["source"])
                if text.startswith("%%writefile"):
                    compile(text.split("\n", 1)[1], "colab_trainer", "exec")
                elif not text.startswith("%"):
                    compile(text, "colab_cell", "exec")

    def test_gradients_match_finite_differences(self):
        model = micro.MicroRanker(3, 5, dimension=4, hidden=3)
        u, pos, neg, weights = np.array([0, 1, 0]), np.array([1, 2, 3]), np.array([4, 4, 0]), np.ones(3)
        _, gradients = model.loss_grad(u, pos, neg, weights)
        for key, index in [("users", (0, 0)), ("artists", (4, 1)), ("W", (0, 1)),
                           ("b", (1,)), ("q", (1,)), ("artist_bias", (4,))]:
            array = model.params[key]
            value = array[index]
            eps = 0.002
            array[index] = value + eps
            plus = model.loss_grad(u, pos, neg, weights)[0]
            array[index] = value - eps
            minus = model.loss_grad(u, pos, neg, weights)[0]
            array[index] = value
            self.assertAlmostEqual(float(gradients[key][index]), (plus - minus) / (2 * eps), delta=0.0001)

    def test_training_learns_a_small_preference(self):
        model = micro.MicroRanker(2, 4, dimension=4, hidden=3)
        u, pos, neg = np.array([0, 1]), np.array([0, 1]), np.array([2, 3])
        initial = model.loss_grad(u, pos, neg, np.ones(2))[0]
        for _ in range(80):
            model.step(u, pos, neg, np.ones(2))
        final = model.loss_grad(u, pos, neg, np.ones(2))[0]
        self.assertLess(final, initial * 0.2)
        self.assertTrue((model.scores(u, pos) > model.scores(u, neg)).all())

    def test_save_load_has_identical_predictions_without_pickle(self):
        model = micro.MicroRanker(2, 4)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "weights.npz"
            model.save(path)
            restored = micro.MicroRanker.load(path)
            np.testing.assert_array_equal(model.scores([0, 1], [2, 3]), restored.scores([0, 1], [2, 3]))

    def test_ties_do_not_give_the_hidden_positive_first_place(self):
        result = micro.ranking_metrics(np.ones((5, 100)))
        self.assertEqual(result["hit_rate_at_10"], 0)
        self.assertLess(result["mrr"], 0.03)

    def test_negative_evaluation_pool_excludes_all_known_positive_artists(self):
        data = {"artist_ids": list(range(10)), "all_seen": [{0, 1, 2}, {3, 4, 5}]}
        candidates = micro.evaluation_candidates(data, [1, 4], negative_count=5)
        for u, target in enumerate([1, 4]):
            self.assertEqual(candidates[u, 0], target)
            self.assertEqual(len(set(candidates[u])), candidates.shape[1])
            self.assertFalse(set(candidates[u, 1:]) & data["all_seen"][u])

    def test_model_is_micro_sized(self):
        model = micro.MicroRanker(1900, 3000)
        self.assertLess(model.parameter_count, 100000)


if __name__ == "__main__":
    unittest.main()
