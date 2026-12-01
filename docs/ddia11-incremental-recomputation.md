# 遅れて届くイベントから日次集計を再計算する

## 要点

この実験は、遅れて届くイベントを含む日次集計を dbt incremental model で再計算します。
集計は `account_id` と `event_date` の粒度で、最新日から過去 7 暦日を置き換えます。
`ingested_through` はコンパイル時に厳密な日時として読み込み、同じ形式へ正規化します。
NULL のイベント ID とアカウント ID は集計から除き、拒否ビューで理由を確認します。
実行先には一意な Compose project 名と専用ポートを使い、既定の DB volume から分離します。
fixture data test は初回、遅延反映後、再実行後、full-refresh 後の全出力を比較します。
dbt/Postgres adapter を使った実測は未完了です。

## 処理の流れ

```mermaid
flowchart LR
    Seed[追記済みイベント] --> Reject[不正行の理由を記録]
    Seed --> Filter[有効行を選択]
    Filter --> Window[直近7暦日を再集計]
    Window --> Replace[account_idと日付の粒度で置換]
```

## 実験データ

`application/seeds/practice_events.csv` は、同じアカウントの日次集計に加わる 6 件の有効イベントを含みます。
`evt-late` は発生日時が 2026-01-08 で、到着日時が 2026-01-11 12:00 です。
`evt-old-late` は 2026-01-02 に発生し、2026-01-11 13:00 に到着するため、7 日間の通常再計算から外れます。
`evt-null-account` はアカウント ID が NULL のため、集計から除外して拒否ビューに記録します。
イベント ID が NULL の行も集計から除外し、拒否ビューに記録します。

## 実行手順

1. リポジトリのルートで一意な Compose project 名と実験用ポートを設定します。
   Compose project ごとに container と named volume が分かれます。
   既定の開発 DB は停止せず、同じ volume を再利用しません。

   ```bash
   export DDIA_COMPOSE_PROJECT="dbt-ddia-$(python3 -c 'import uuid; print(uuid.uuid4().hex[:8])')"
   export DDIA_LAB_PROJECT="$DDIA_COMPOSE_PROJECT"
   export DDIA_COMPOSE_FILE="$PWD/docker-compose.ddia.yml"
   export DBT_PRACTICE_PORT=55432
   ddia_compose() {
     if [[ ! ${DDIA_COMPOSE_PROJECT:-} =~ ^dbt-ddia-[0-9a-f]{8}$ ]] ||
        [[ ${DDIA_COMPOSE_PROJECT:-} != "${DDIA_LAB_PROJECT:-}" ]]; then
       printf '%s\n' 'Invalid lab project name' >&2
       return 1
     fi
     docker compose --env-file /dev/null -f "$DDIA_COMPOSE_FILE" -p "$DDIA_COMPOSE_PROJECT" "$@"
   }
   printf '%s\n' "$DDIA_COMPOSE_PROJECT"
   ddia_compose config --quiet
   docker volume ls --filter "label=com.docker.compose.project=$DDIA_COMPOSE_PROJECT"
   lsof -nP -iTCP:"$DBT_PRACTICE_PORT" -sTCP:LISTEN
   ddia_compose up -d --build
   ddia_compose ps
   cd application
   uv sync
   source .venv/bin/activate
   dbt deps
   dbt debug --profiles-dir . --target ddia
   ```

   volume の一覧は起動前には空で、ポート確認には出力がなく、`ps` には実験用の `db` が表示されることを確認します。
   `lsof` が 55432 の listener を表示した場合は別の空きポートを選び、`DBT_PRACTICE_PORT` を変更してから Compose と dbt を実行します。
   `docker-compose.ddia.yml` は専用 volume を PostgreSQL 18 のデータディレクトリの親にマウントし、localhost の専用ポートへ接続します。
   `ddia` target はラボの fixture を有効にします。

2. 実験専用 Seed をロードし、遅延イベントの到着前を表す締切で初期集計を作ります。
   初期化 SQL は `dbt_dev.users` に ID 付きの 3 行を作成します。
   `--full-refresh` は新しいラボの `practice_events` seed と `daily_event_totals` のみに適用します。

   ```bash
   dbt seed --profiles-dir . --target ddia --select practice_events --full-refresh
   dbt run --profiles-dir . --target ddia --select daily_event_totals --full-refresh \
     --vars '{"ingested_through": "2026-01-11 00:00:00"}'
   dbt run --profiles-dir . --target ddia --select practice_event_rejections user_name
   dbt test --profiles-dir . --target ddia \
     --select daily_event_totals_matches_fixture daily_event_totals_have_unique_grain \
       practice_event_rejections_matches_fixture user_name_normalization_matches_fixture \
       daily_event_totals practice_event_rejections user_name user_name_is_not_blank \
     --vars '{"expect_late_event": false, "include_old_late_event": false}'
   ```

3. 締切を遅延イベントの到着後へ進め、集計モデルを再実行します。

   ```bash
   dbt run --profiles-dir . --target ddia --select daily_event_totals \
     --vars '{"ingested_through": "2026-01-12 00:00:00"}'
   dbt test --profiles-dir . --target ddia \
     --select daily_event_totals_matches_fixture daily_event_totals_have_unique_grain \
       practice_event_rejections_matches_fixture user_name_normalization_matches_fixture \
       daily_event_totals practice_event_rejections user_name user_name_is_not_blank \
     --vars '{"expect_late_event": true, "include_old_late_event": false}'
   ```

4. 同じ締切でもう一度実行し、行数と合計が変わらないことを確認します。

   ```bash
   dbt run --profiles-dir . --target ddia --select daily_event_totals \
     --vars '{"ingested_through": "2026-01-12 00:00:00"}'
   dbt test --profiles-dir . --target ddia \
     --select daily_event_totals_matches_fixture daily_event_totals_have_unique_grain \
       practice_event_rejections_matches_fixture user_name_normalization_matches_fixture \
       daily_event_totals practice_event_rejections user_name user_name_is_not_blank \
     --vars '{"expect_late_event": true, "include_old_late_event": false}'
   ```

5. 全期間再構築を対照として実行し、lookback 外の到着も反映されることを確認します。
   `--full-refresh` の対象は新しいラボの `daily_event_totals` だけです。

   ```bash
   dbt run --profiles-dir . --target ddia --select daily_event_totals --full-refresh \
     --vars '{"ingested_through": "2026-01-12 00:00:00"}'
   dbt test --profiles-dir . --target ddia \
     --select daily_event_totals_matches_fixture daily_event_totals_have_unique_grain \
       practice_event_rejections_matches_fixture user_name_normalization_matches_fixture \
       daily_event_totals practice_event_rejections user_name user_name_is_not_blank \
     --vars '{"expect_late_event": true, "include_old_late_event": true}'
   ```

## 仮説と予測

**仮説**：`evt-late` の発生日は初回集計済みでも、到着日が締切の後であれば再実行時に同じ日次粒度を置き換えます。

**予測**：初回実行では `acct-a` の 2026-01-08 集計が 2 件、合計 8 になります。
締切を 2026-01-12 に進めると、その粒度が 3 件、合計 12 になります。
`practice_event_rejections` には `evt-null-account` と `missing account_id`、NULL のイベント ID と `missing event_id` が現れます。
`evt-old-late` は 7 日 lookback の通常実行では出力されません。
同じ締切を再実行しても全出力行は同一で、`acct-a` と 2026-01-08 の組み合わせは 1 行のままです。
full-refresh 対照では `acct-a` の 2026-01-02 集計が 1 件、合計 100 で追加されます。
`daily_event_totals_matches_fixture` と `practice_event_rejections_matches_fixture` は、モデルの全出力と期待行の差分を返します。
`user_name_normalization_matches_fixture` は NULL、空白だけ、片側だけの名前要素に対する正規化結果を検査します。

入力の `users` は `dbt_dev` にあり、モデルは既定のスキーマ名生成により `dbt_dev_dbt_dev` に作成されます。
確認には次の SQL を使います。

```sql
select account_id, event_date, event_count, total_amount
from dbt_dev_dbt_dev.daily_event_totals
order by event_date, account_id;

select event_id, rejection_reason
from dbt_dev_dbt_dev.practice_event_rejections;
```

期待値と異なる場合は、`ingested_through` の値、Seed の列型、`daily_event_totals` の再計算条件を順に確認します。
モデルの `unique_key` は行の置換に使われるため、NULL を許容しません。

## 異常系

- `--vars '{"ingested_through": "2026-1-8 00:00:00"}'` は正規化後の文字列が入力と一致しないため、コンパイルエラーになります。
- `--vars '{"ingested_through": "2026-02-30 00:00:00"}'` は実在しない日付のため、日時解析時にコンパイルエラーになります。
- 7 暦日より古いイベントは通常の incremental run から漏れます。
  fixture test は `evt-old-late` が初回 incremental 出力にないことを検査します。
  全期間再構築では同じ fixture test に追加の期待行を渡し、`evt-old-late` が現れることを検査します。
- NULL の `event_id` または `account_id` は日次集計に入らず、拒否ビューのテスト対象として残ります。
- 両方の名前要素が NULL または空白だけなら `user_name` は NULL を返し、`not_null` テストが違反を検出します。

## 実測結果

この作業では dbt の実行環境と Postgres が利用できず、Seed、model、data test は実行していません。
YAML の構文解析は `dbt_project.yml`、profile、Compose 設定、model properties で成功しました。
`docker compose ... config --quiet` の静的設定検証は成功しましたが、Docker API は利用できず container は起動していません。
dbt 実行ファイルも未導入でした。
Python 標準ライブラリで CSV の到着締切と lookback を計算すると、初回は 3 行、遅延反映後も 3 行、全期間再構築は 4 行になりました。
`acct-a` の 2026-01-08 は `[2, 8]` から `[3, 12]` へ変わり、通常再計算のあとに同じ計算を繰り返すと全行が一致しました。
この fixture 計算は入力と予測値の整合性だけを確かめ、dbt SQL や adapter の動作を検証しません。
同じ標準ライブラリの日時解析では正規形式を受け入れ、形式違い、実在しない日付、SQL 断片に似た入力を拒否しました。
この確認も dbt Jinja のコンパイル試験ではありません。
dbt Jinja compile、初回/遅延/repeat/full-refresh の fixture data test、PostgreSQL adapter の実行は未実施です。

## 業務での適用

この形は、日々追記され、数日遅れの到着があり得る注文や利用イベントの日次集計に適します。
lookback はデータ到着の遅延実績と訂正 SLA に合わせて決めます。
イベント発生時刻と到着時刻を別に保持し、出力粒度を一意なキーで定めると、到着後の再計算対象を説明できます。
このモデルは追記される入力と前進する到着締切を前提とします。
締切の巻き戻し、削除、あるいはキーに対応する全イベントの消滅では、更新候補が現れず既存行が残る場合があります。
7 日を超える訂正も含め、対象日を指定したバックフィルの設計や全期間再構築が必要です。
遅延に上限を置けないデータや削除・履歴追跡が必要なデータには、この固定 lookback を単独では採用しません。

## ラボの片付け

この手順は実験用 Compose project の container と volume だけを対象にします。
`dbt_dev` のテーブルを個別に削除したり、既定 project の volume を変更したりしません。
最初に同じシェルの `DDIA_COMPOSE_PROJECT` が実験時に表示された値であることを確認します。

次の preview で project と volume の名前および label を確認します。

```bash
printf '%s\n' "$DDIA_COMPOSE_PROJECT"
ddia_compose ps --all
docker volume ls --filter "label=com.docker.compose.project=$DDIA_COMPOSE_PROJECT"
docker volume inspect "${DDIA_COMPOSE_PROJECT}_db_data"
```

volume 名と project label が実験開始時に表示した値と一致する場合に限り、次の操作を実行します。
確認入力が一致しない場合は削除しません。
volume 削除後は初期化 SQL と Seed から新しいラボを作成できます。
この作業では Docker API に接続できなかったため、container の停止、volume preview、volume 削除は実行していません。

```bash
printf '削除対象の project 名を入力: '
read -r DDIA_CONFIRM_PROJECT
if [[ $DDIA_CONFIRM_PROJECT == "${DDIA_COMPOSE_PROJECT:-}" ]]; then
  ddia_compose down --volumes
else
  printf '%s\n' 'Project name did not match; no action taken' >&2
fi
```

削除後の確認:

```bash
docker volume ls --filter "label=com.docker.compose.project=$DDIA_COMPOSE_PROJECT"
```

最後の volume 一覧が空なら、実験用 volume が除去されています。
`docker volume prune` は他のプロジェクトの volume も対象にするため使いません。

## 理解度の確認

1. `event_date` と `ingested_at` を分ける理由は何ですか。
2. `evt-late` が再実行で集計に入る根拠はどの条件ですか。
3. 8 日より古いイベントや削除イベントが来た場合、どの追加手順が必要ですか。

<details>
<summary>回答例</summary>

1. 発生時刻で集計し、到着時刻で初回実行からの可視性を決めるためです。
2. 到着締切を進めたうえで、イベント日が既存の最新日から 6 日以内にあるためです。
3. fixture test で通常 incremental run では行がなく、full-refresh 対照後は同じ行が現れることを確認します。

</details>

`user_name` は NULL を含む名前要素を空白文字列へ変換せず、両方が欠けた名前を NULL として返します。
既存の `not_null` テストはそのデータ品質違反を検出します。
`user_name_is_not_blank` は空白だけの値を検出します。

## 根拠

- [System Design Learning Guide: 第26章 バッチ処理](https://github.com/shun198/system-design-learning-guide/blob/ec8d32b1aaa6db28b4ce0219a135ea45c4974185/docs/26-batch-processing/README.md) は、この実験の理論を扱う章です。
- [Argo Workflows: DAG retry and atomic publication experiment](https://github.com/shun198/argo-workflows-practice/blob/1dbc0324b02c145e128ee5e2af1f5ccfcc83868b/modules/10-argo-workflows/reference/dag-retry-publish/README.md) は、依存関係、再試行、出力公開を扱う関連実験です。
- Martin Kleppmann、Chris Riccomini 著『データ指向アプリケーションデザイン 第2版』、11章「バッチ処理」pp.462, 477、12章 12.2.3「状態、ストリーム、イミュータビリティ」p.505、12.3.2「時間という概念を考える」p.515。
- [dbt incremental models](https://docs.getdbt.com/docs/build/incremental-models) は入力フィルターと `unique_key` の動作を説明しています。
- [dbt incremental strategies](https://docs.getdbt.com/docs/build/incremental-strategy) は `delete+insert` がキーに合う既存行を置き換える方法を説明しています。
- [dbt seed](https://docs.getdbt.com/docs/build/seeds) は Seed を CSV からロードする方法を説明しています。
- [dbt column_types](https://docs.getdbt.com/reference/resource-configs/column_types) は Seed の列型を明示する方法を説明しています。
- [dbt modules](https://docs.getdbt.com/reference/dbt-jinja-functions/modules) は Jinja 内の `datetime` モジュールを説明しています。
- [dbt exceptions](https://docs.getdbt.com/reference/dbt-jinja-functions/exceptions) はコンパイル時エラーの出し方を説明しています。
- [Docker Compose project name](https://docs.docker.com/compose/how-tos/project-name/) は同じ Compose 設定を異なる project 名で分離する方法を説明しています。
- [docker compose down](https://docs.docker.com/reference/cli/docker/compose/down/) は `--volumes` が Compose 管理の volume を削除する動作を説明しています。
- [PostgreSQL 公式イメージの PGDATA](https://github.com/docker-library/docs/blob/master/postgres/README.md#pgdata) は PostgreSQL 18 のデータディレクトリと volume の配置を説明しています。
