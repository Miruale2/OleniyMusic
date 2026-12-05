#!/usr/bin/env python3
"""Generate a self-contained Colab notebook from the tested trainer."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def cell(kind, source, name):
    result = {"cell_type": kind, "id": name, "metadata": {}, "source": source.splitlines(keepends=True)}
    if kind == "code":
        result.update(execution_count=None, outputs=[])
    return result


def build():
    trainer = (ROOT / "micro_recommender.py").read_text()
    return {
        "cells": [
            cell("markdown", """# Oleniy Music — micro neural recommender (research)

Самодостаточный CPU-ноутбук: **не требует git clone, GitHub token или Google Drive**.
Выберите Runtime → Run all. NumPy-тренер включён ниже целиком.
Нужна ручная проверка лицензии и изменение `ACCEPT_NONCOMMERCIAL_RESEARCH` на `True`.

Данные: Last.fm HetRec 2011, https://grouplens.org/datasets/hetrec-2011/ .
Исходная лицензия: https://files.grouplens.org/datasets/hetrec2011/hetrec2011-lastfm-readme.txt .
Non-commercial use only; для коммерции нужно согласование с Last.fm.

Это модель **user → artist**, не распознавание аудио и не production next-track.
Статический random holdout, а не temporal split; positive + 99 sampled negatives,
а не full-catalog ranking. Новые пользователи приложения требуют отдельного fallback.
Модель не загружает частную библиотеку, OAuth, пароли или музыкальные файлы.
""", "overview"),
            cell("code", "%pip install -q 'numpy>=1.26,<3'\n", "install"),
            cell("code", "%%writefile /content/micro_recommender.py\n" + trainer, "trainer"),
            cell("code", """ACCEPT_NONCOMMERCIAL_RESEARCH = False  # Прочитайте лицензию и измените на True.
if not ACCEPT_NONCOMMERCIAL_RESEARCH:
    raise RuntimeError("Нужно явное согласие с research-only лицензией Last.fm.")

import importlib.util
from pathlib import Path
import tempfile

spec = importlib.util.spec_from_file_location("micro", "/content/micro_recommender.py")
micro = importlib.util.module_from_spec(spec)
spec.loader.exec_module(micro)

dataset = micro.download_dataset(Path("/content/data/hetrec2011-lastfm-2k.zip"))
data = micro.prepare_dataset(dataset, seed=42, max_artists=10000, include_tags=True)
# Уникальные user–artist пары из прослушиваний и явных тегов, не копии/эпохи.
print("Unique training interactions:", len(data["pairs"]))
# Повторный Run all создаёт новую папку; не перезаписываем прошлые веса.
output = Path(tempfile.mkdtemp(prefix="oleniy-micro-", dir="/content"))
results = micro.train(data, output, epochs=40, seed=42)
print("Weights:", output / "micro_artist_ranker.npz")
print("Parameters:", results["parameter_count"])
print("Neural beats popularity NDCG:", results["beats_popularity_ndcg"])
""", "train"),
            cell("code", """import json
print(json.dumps(results["test"], indent=2))
if not results["beats_popularity_ndcg"]:
    print("Нет подтверждённого улучшения над popularity: не включаем модель в production.")

# Пример: рекомендуем неизвестных исполнителей известному dataset user.
# Это не сопоставление с приватным аккаунтом приложения.
import numpy as np
user_index = 0
candidate_ids = np.array(sorted(set(range(len(data["artist_ids"]))) - data["all_seen"][user_index]))
model = micro.MicroRanker.load(output / "micro_artist_ranker.npz")
scores = model.scores(np.full(len(candidate_ids), user_index), candidate_ids)
for item in candidate_ids[np.argsort(-scores)[:10]]:
    print(data["artist_names"][int(item)])
""", "evaluate"),
            cell("code", """from google.colab import files
import shutil

# Веса, словарь, метрики, model card, SHA256SUMS — без исходного датасета.
archive = shutil.make_archive(str(output), "zip", output)
files.download(archive)
""", "download"),
        ],
        "metadata": {
            "colab": {"name": "Oleniy_Micro_Recommendations.ipynb", "provenance": []},
            "kernelspec": {"display_name": "Python 3", "language": "python", "name": "python3"},
            "language_info": {"name": "python"},
        },
        "nbformat": 4, "nbformat_minor": 5,
    }


if __name__ == "__main__":
    path = ROOT / "Oleniy_Micro_Recommendations.ipynb"
    path.write_text(json.dumps(build(), ensure_ascii=False, indent=1) + "\n")
    print(path)
