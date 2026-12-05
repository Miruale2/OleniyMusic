# Фактический локальный прогон — 4 декабря 2026

## V2 · 100000+ обучающих взаимодействий

Локальный CPU/NumPy, seed 42, max_artists=10000, include_tags=true,
40 эпох (лучший checkpoint на эпохе 30), 16-D embeddings, MLP 8 units.
Всего 143233 уникальные user–artist пары: прослушивания плюс явные artist tags.
После holdout и фильтрации **106965 обучающих пар**, 1516 пользователей,
10000 артистов, 194400 параметров. Веса NPZ: 721681 bytes.

Тест: 1 held-out positive + 99 unseen negatives, random leave-two-out,
не временной next-song и не full-catalog. Validation выбирает checkpoint.

| Метод v2 | HitRate@10 | NDCG@10 | MRR |
|---|---:|---:|---:|
| Neural | 0.776385 | 0.568679 | 0.513897 |
| Popularity | 0.657652 | 0.431726 | 0.374826 |
| Random | 0.103562 | 0.046400 | 0.051930 |

V1/v2 имеют разные составы пользователей/артистов: числа между версиями
не доказывают улучшение на одинаковой выборке. Go-профиль нового app user
является отдельно неоценённым адаптером. Нет заявлений о запуске в Colab.
Go-export без dataset user embeddings: 3658028 bytes, SHA-256
`002b62476c1731fe6b2ed86d35eb6e0a93a78633fbbbd6da39e887a63acfc681`.
Четыре golden predictions реальных весов совпали Go/NumPy с допуском 1e-5.
Лицензия non-commercial research. Модель не встроена в APK, веса не опубликованы
в репозитории. Первоначально исследовательский сервер был доступен только через
SSH-туннель; 2026-12-05 включён HTTPS для некоммерческого тестирования.

## V1 · предыдущий прогон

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
