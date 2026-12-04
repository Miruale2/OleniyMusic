# Микромодель рекомендаций (следующая версия, research prototype)

Цель: проверяемый маленький neural ranker, а не «нейросеть обучилась» без
весов/метрик. NumPy CPU, без PyTorch/CUDA; стандартный Colab runtime подходит.

**Доступа к вашему Colab из текущего рабочего окружения нет.** Ноутбук
`Oleniy_Micro_Recommendations.ipynb` самодостаточен: загрузите его в Colab и
выполните Run all. Источник trainer включён в ноутбук, GitHub token не нужен.
Не требуются Google Drive, библиотека приложения, пароли или музыка.
Нельзя утверждать, что локальный прогон был выполнен в Colab.

## Данные и ограничения

Используется публичный **Last.fm HetRec 2011 (2k users)** от GroupLens:
`https://grouplens.org/datasets/hetrec-2011/`.
Архив около 2.6 MB, SHA-256 закреплён в trainer. Лицензия **non-commercial**:
ноутбук/CLI требуют явного согласия на исследовательский режим. Для коммерции
нужно согласование с Last.fm либо обучение на собственных согласованных данных.
Датасет/веса не коммитятся и автоматически в app/публичные релизы не попадают.

Это взаимодействия **пользователь–исполнитель**, не треки и не аудио.
Модель ранжирует известных исполнителей известным dataset users. Она ещё
не умеет рекомендовать новому пользователю приложения без истории.
Не добавляется в release 1.3.6. Требуется отдельная интеграция в следующую версию.

## Архитектура и baseline

- user/item embeddings по 16 float32;
- произведение embeddings → MLP 8 tanh units → один score;
- residual dot-product и artist bias, pairwise BPR objective;
- до 3000 исполнителей, менее 100 000 обучаемых параметров;
- train-only vocabulary, отдельные validation/test artists per user;
- deterministic random split, **не chronological next-song validation**;
- early stopping только по validation NDCG@10, test считается после обучения;
- единые фиксированные candidate pools (positive + 99 unseen negatives) для
  neural, popularity и random baselines. Метрики не сравнимы с full-catalog.
- при одинаковых score target не получает первое место за счёт позиции.

Нельзя обещать улучшение: `metrics.json` честно показывает
`beats_popularity_ndcg`, loss, epoch, размеры, seed и полный evaluation protocol.
Production нуждается в событиях listen/skip/like с consent, временном split,
fallback по контенту/популярности, защите от повторов и онлайн-оценке.

## Локальная проверка

```sh
python3 -m pip install -r ml/requirements.txt
python3 -m unittest discover -s ml/tests -v
python3 ml/micro_recommender.py --accept-noncommercial \
  --dataset .tools/recommender-data/hetrec2011-lastfm-2k.zip \
  --output ml/artifacts/micro-v1 --epochs 20
```

Результат: `micro_artist_ranker.npz` (без pickle), `metrics.json`,
`vocabulary.json`, `MODEL_CARD.md`, `SHA256SUMS`. Метаданные явно указывают
research license, ограничения и фактические метрики.
