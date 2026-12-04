# Фактический локальный прогон — 4 декабря 2026

**Среда: локальный CPU/NumPy, не Google Colab.**
Самодостаточный Colab notebook запускает тот же trainer; доступ к runtime
пользователя не подключён, запуск в Colab не заявляется.

Dataset: Last.fm HetRec 2011, reviewed archive SHA-256
`6738f48195667ff03caaab4d32ca9a3133d8cc026b7c3cdaf6ce1010e913c59c`.
Использование non-commercial research; приложение/релизы не включают эти веса.

Параметры запуска: seed 42, 3000 artists, 16-D embeddings, 8 hidden units,
20 epochs, batch 1024, BPR + Adagrad. Validation выбрала epoch **17**.
**68 776 параметров**, сжатые float32 weights **255 489 bytes**.
Train: **44 980** user-artist пар; evaluation: **1102 users**.

Протокол: leave-two-artists-out per user, train-only artist vocabulary.
Отдельные validation/test target. Одинаковые фиксированные пулы из одного
positive и 99 unseen negatives для всех методов. Это **не** временной
next-song тест и **не** full-catalog ranking.

| Метод | HitRate@10 | NDCG@10 | MRR |
|---|---:|---:|---:|
| Neural micro ranker | 0.739564 | 0.497670 | 0.432623 |
| Popularity (train only) | 0.560799 | 0.337705 | 0.286796 |
| Random | 0.100726 | 0.044191 | 0.049106 |

Проверено: численные градиенты против finite differences, обучение на
маленьком предпочтении, идентичные predictions после save/load
(`allow_pickle=False`), корректность evaluation negatives и tie handling.

Артефакты находятся только локально в `ml/artifacts/micro-v1/`.
В git не входят dataset, weights, training archive или пользовательские логи.
Эти метрики не доказывают улучшение в реальном OleniyMusic: нужны собственные
consented listen/skip/like события, cold-start, online A/B и отдельный rollout.
