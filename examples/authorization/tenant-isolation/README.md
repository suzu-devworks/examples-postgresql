# PostgreSQL の RLS によるテナント分離

複数テナントが同じ PostgreSQL データベースを利用する場合に、行レベルセキュリティ
（Row-Level Security、RLS）でテナントごとのデータを分離する方法を検討します。

ここではテナント境界のみに着目します。同一テナント内のユーザーごとの認可や、テナント間のデータ共有は扱いません。

## 基本方針

[認可パターン共通の基本方針](../README.md#基本方針)を前提とします。

- リクエストごとにトランザクション内で `app.tenant_id` を設定し、操作対象のテナントを表します。
- 現在のテナントは自分のデータを参照・作成・更新・削除できますが、他テナントのデータにはアクセスできません。
- `SELECT` による不可視化だけでなく、`INSERT`・`UPDATE` による越境や制約違反から他テナントのデータが
  推測される経路も検討します。ただし、すべての情報漏洩経路を防ぐことは保証しません。

## 検討した方式

| 方式 | メリット | デメリット | 判断 |
|---|---|---|---|
| テナントごとに DB を分ける | 分離範囲とバックアップ単位を明確にできる | 接続、マイグレーション、テナント横断処理の管理が増える | 今回は対象外 |
| テナントごとにスキーマを分ける | 1 つの DB でオブジェクトを分けられる | スキーマごとの権限・マイグレーション管理が増える。`search_path` だけでは分離できない | 今回は対象外 |
| アプリケーションで絞り込む | 実装が単純でクエリごとに柔軟に制御できる | 条件の付け忘れや別の SQL 経路を DB 側で防げない | 単独では採用しない |
| 同じ DB で RLS を使う | 共通 DB ロール、コネクションプール、テーブル構造を維持したまま DB 側でも境界を強制できる | テナント ID の設定・解除を正しく行うことが前提になる | 今回採用 |

### テナントごとに DB を分ける

DB 単位で接続先が分かれるため、バックアップや復旧をテナントごとに行いやすく、分離範囲も明確です。
一方、接続先、マイグレーション、共有設定の管理がテナント数に応じて増えます。
また、テナント横断の集計やデータ参照には、複数 DB をまたぐ仕組みが必要です。

### テナントごとにスキーマを分ける

1 つの DB 内でテナントごとにテーブル群を分けられ、DB 分離より接続管理を共通化しやすくなります。
一方、スキーマごとの権限付与とマイグレーション管理が必要です。
`search_path` は名前解決の仕組みであり、DB 権限と組み合わせないと分離の保証にはなりません。

### アプリケーションで絞り込む

すべてのクエリにテナント条件を付ける方式で、既存のデータ構造や DB 設定を大きく変えずに実装できます。
ただし、条件の付け忘れや `JOIN`、管理機能など別の SQL 経路からの越境を DB 側では防げません。
アプリケーション側の認可対策としては併用しますが、テナント境界の唯一の防御にはしません。

この例では、共通スキーマとマイグレーションを維持できること、DB 側で条件の付け忘れを
防げることを重視して RLS を採用します。アプリケーションでの絞り込みも併用できますが、
RLS だけに依存せず、認証や入力検証などの既存の対策も引き続き必要です。

## データモデルとキー

```mermaid
erDiagram
    tenants ||--o{ users : "contains"
    tenants ||--o{ documents : "contains"
    users ||--o{ documents : "creates"

    tenants {
        uuid id PK
        text name
    }

    users {
        uuid tenant_id PK, FK
        uuid id PK
        text username UK "UNIQUE with tenant_id"
    }

    documents {
        uuid tenant_id PK, FK
        uuid id PK
        uuid created_by FK "references users with tenant_id"
        text title
    }
```

| テーブル | 役割 |
|---|---|
| `tenants` | テナントの一覧を管理します |
| `users` | テナントに属するユーザーを管理します |
| `documents` | テナント分離を検証するデータを管理します |

`users` と `documents` は、それぞれ `(tenant_id, id)` を主キーとします。
`id` は UUID で、内部キーおよび Web API の識別子として共通利用し、別の公開 ID は設けません。
UUID v4、v7 のどちらでも `uuid` 型へ格納できます。外部システムの ID を保持する場合は、別カラムを検討します。
キー方式の比較と採用理由は、後述の[キー設計の検討](#キー設計の検討)を参照してください。

## RLS ポリシー

`users` と `documents` で RLS を有効にし、現在のテナントと行の `tenant_id` が一致することを
`RESTRICTIVE` ポリシーで必須条件にします。

```sql
CREATE POLICY documents_tenant_isolation ON app.documents
AS RESTRICTIVE FOR ALL TO app_runtime
USING (tenant_id = app.get_current_tenant_id())
WITH CHECK (tenant_id = app.get_current_tenant_id());
```

PostgreSQL が行を許可するには、実行するロールと操作に適用されるポリシーについて、次の両方を満たす必要があります。

```text
PERMISSIVE ポリシーのどれかが真
AND
RESTRICTIVE ポリシーがすべて真
```

`RESTRICTIVE` ポリシーだけでは行を許可できないため、この例では条件をすべて許可する
`true` の `PERMISSIVE` ポリシーも作成します。実際の判定では、次のポリシーが組み合わさります。

| テーブル | ポリシー | 種類 | 対象 | 条件 |
|---|---|---|---|---|
| `users` | `users_tenant_isolation` | `RESTRICTIVE` | すべての操作 | `tenant_id` が現在のテナントと一致する |
| `users` | `users_tenant_access` | `PERMISSIVE` | `SELECT` | `true` |
| `documents` | `documents_tenant_isolation` | `RESTRICTIVE` | すべての操作 | `tenant_id` が現在のテナントと一致する |
| `documents` | `documents_tenant_access` | `PERMISSIVE` | すべての操作 | `true` |

したがって、実質的な条件は `PERMISSIVE` 条件の `true` と、`RESTRICTIVE` 条件の
`tenant_id = app.get_current_tenant_id()` の両方を満たすことです。
`PERMISSIVE` ポリシーが `true` でも、`RESTRICTIVE` ポリシーがテナント境界を強制します。
テナント ID が未設定の場合は `app.get_current_tenant_id()` が `NULL` を返すため、一致する行はありません。

### ユーザー権限のポリシーを追加する場合

`PERMISSIVE` ポリシーは `OR` で結合されます。そのため、広い `true` を残したまま
ユーザーごとの条件を別の `PERMISSIVE` ポリシーとして追加しても、`true` と条件が `OR` で結合され、
新しい条件による制限は効きません。

同一テナント内のユーザー権限を追加するときは、`users_tenant_access` または
`documents_tenant_access` を適切な条件に置き換えます。すべての操作に必ず適用する条件は
`RESTRICTIVE` ポリシーとして追加し、許可する条件の候補は `PERMISSIVE` ポリシーとして表現します。

### `USING` と `WITH CHECK`

`USING` は既存行を操作対象にできるか、`WITH CHECK` は書き込む値が許可されるかを判定します。

| 操作 | `USING` | `WITH CHECK` |
|---|---|---|
| `SELECT` | 参照する既存行を判定する | 使用しない |
| `INSERT` | 使用しない | 新しく挿入する行を判定する |
| `UPDATE` | 更新前の行を判定する | 更新後の行を判定する |
| `DELETE` | 削除する既存行を判定する | 使用しない |

このため、他テナントの行を対象とする `UPDATE` や `DELETE` は `USING` で候補から除外され、0 件になります。
一方、他テナントの行を `INSERT` する、または更新後の `tenant_id` を他テナントに変更する操作は
`WITH CHECK` に違反し、エラーになります。

`UPDATE` の `WITH CHECK` を省略すると、そのポリシーの `USING` が更新後の行にも使われます。
この例では読み取りと書き込みの判定を明確にするため、両方を明示しています。
操作の内容によっては、必要な列の `SELECT` 権限と `SELECT` ポリシーも併せて必要です。

## DB ロールと接続コンテキスト

| DB ロール | 役割 |
|---|---|
| `app_owner` | スキーマ・テーブルの所有者。ログイン不可 |
| `app_runtime` | アプリケーションの接続に使用するログインロール |

検証では管理者から `SET ROLE app_runtime` で `app_runtime` ロールに切り替えます。
実際の接続で使う場合は、パスワードなどの認証方法を別途設定してください。
`app_runtime` には `users` の `SELECT` と `documents` の
`SELECT`・`INSERT`・`UPDATE`・`DELETE` のみを付与し、`tenants` への権限は付与しません。
SQL 権限があっても RLS を満たさない行にはアクセスできず、RLS が許可しても SQL 権限がなければ操作できません。

スーパーユーザーと `BYPASSRLS` を持つロールは RLS を迂回します。テーブル所有者も通常は迂回します。
`app_owner` はスキーマとテーブルの管理専用で、アプリケーションには使いません。
テーブル所有者にも RLS を適用したい場合は、`FORCE ROW LEVEL SECURITY` を指定します。
通常、そこまで制限するケースは少ないです。
アプリケーションには、RLS を迂回できない `app_runtime` を使います。

アプリケーションは、トランザクションの開始時に、認証済みのテナント ID を PostgreSQL の設定パラメータ
（カスタム設定）に設定します。

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SELECT * FROM app.documents
WHERE tenant_id = app.get_current_tenant_id();
COMMIT;
```

`SET LOCAL` はトランザクション終了時に元に戻るため、コネクションプールで別テナントの値が残る事故を防げます。
`SET`（`LOCAL` なし）は使わないこと。未設定の場合、`app.get_current_tenant_id()` は `NULL` を返し、
`RESTRICTIVE` ポリシーを満たさないため、何も参照・操作できません。
空のテナント ID も `NULL` として扱い、不正な UUID はエラーになります。

この設定値を DB は認証していません。`app_runtime` の権限で任意の SQL を実行できる相手は別のテナント ID を
設定できます。アプリケーションが正しいテナントを設定することが信頼の前提であり、
SQL インジェクションなどへの対策や、より強いコンテキスト検証は別途必要です。

## キー設計の検討

ここでは、`id` を単一のサロゲートキーとして全テナントで一意にする方式と、
`(tenant_id, id)` を主キーとする複合キー方式を比較します。
複合キー方式でも `id` はアプリケーションで生成する UUID であり、`id` 単独の一意性を
テナントごとに限定します。

| 観点 | 単一のサロゲートキー | `(tenant_id, id)` の複合キー |
|---|---|---|
| 識別 | `id` だけで行を識別できる | テナントコンテキストと `id` で行を識別する |
| 参照 | クエリや外部キーを単純にできる | 参照する側にも `tenant_id` が必要になる |
| 一意性 | 他テナントを含めて重複できない | 異なるテナント間では同じ `id` を使える |
| インデックス | `id` だけの検索に適する | `tenant_id` から絞り込むアクセスに適する |
| キーの管理 | OR マッパーなどに対応しやすい | 複合主キーへの対応や API・キャッシュのキー設計が必要 |

単一のサロゲートキーだけを主キーと外部キーに使う場合、`documents.tenant_id` と
参照先の `users.tenant_id` が一致することを DB の外部キーでは確認できません。
たとえば、`Tenant A` のドキュメントから `Tenant B` のユーザーを参照できてしまうため、
一意制約 `UNIQUE (tenant_id, id)` を追加したうえで、外部キーにも両方の列を使う必要があります。
全テナントで一意な `id` と併用する場合は、インデックスが増え、複合キーとの運用上の利点は薄くなります。

また、RLS は一意制約や外部キー制約を隠しません。全テナントで一意な ID や業務上の一意制約を使うと、
重複時のエラー内容などから、他テナントに同じ値が存在することを推測できる場合があります。
複合キーでは他テナントの値による重複エラーを避けられますが、処理時間や API のエラー応答など、
別の経路の情報漏洩をなくすものではありません。

この例では、次の理由から `users` と `documents` の主キーを `(tenant_id, id)` とします。

- 参照整合性を `tenant_id` の境界と一致させられる。
- 別テナントで同じ ID を使えるため、グローバルな一意制約による推測経路を減らせる。
- RLS のテナント条件と、主キー・外部キー・検索条件の構造をそろえられる。

代わりに、アプリケーションと API では `id` 単独をグローバルな識別子として扱えません。
テナントコンテキストと組み合わせて識別し、キャッシュキーやメッセージにも両方を含めます。
グローバルな公開 ID が要件である場合は、複合キーとは別に公開 ID を設け、漏洩可能性を含めて
一意性とエラー応答を個別に設計します。テナントの移動はどちらの方式でも通常の更新ではなく、
関連データと外部キーを含めた移行処理として扱います。

## インデックスの検討

RLS を有効にしても、テナント条件を支えるインデックスは自動作成されません。
この例では、主キーと一意制約によって作成される B-tree インデックスを利用します。

| インデックスを提供する制約 | 主な用途 |
|---|---|
| `tenants` の `PRIMARY KEY (id)` | `id` によるテナント参照 |
| `users` の `PRIMARY KEY (tenant_id, id)` | テナント内のユーザー参照、`documents.created_by` の参照整合性確認 |
| `users` の `UNIQUE (tenant_id, username)` | テナント内のユーザー名の検索と一意性確認 |
| `documents` の `PRIMARY KEY (tenant_id, id)` | テナント条件による絞り込みと、テナント内のドキュメント参照 |

`tenant_id` と `id` を両方指定する検索では、複合インデックスの列順による性能差はほぼありません。
RLS の条件と `WHERE`・`ORDER BY` を考慮してインデックスを設計するときは、基本的に `tenant_id` を先頭にします。
`(tenant_id, id)` では、`id` を指定しないテナント内の一覧検索にもインデックスを利用できます。
RLS は `tenant_id` 条件を自動適用しますが、アプリケーション側も検索意図を明確にするため条件を明示します。

追加候補は `documents(tenant_id, created_by)` です。
現在の主キーは `created_by` を含まないため、ユーザーを削除・更新するときの外部キー参照確認や、
作成者でドキュメントを検索するときに利用できます。

```sql
CREATE INDEX ix_documents_tenant_created_by
    ON app.documents (tenant_id, created_by);
```

このサンプルの最小構成では追加インデックスを作成しません。実運用では、代表的なデータ量で
`EXPLAIN (ANALYZE, BUFFERS)` を実行し、検索性能、書き込みコスト、インデックス容量を確認して採用します。
`tenant_id` を先頭にする方針も、実際のプランを根拠に必要性を判断します。

## 動作確認結果

[04_tests.sql](./sql/04_tests.sql) を実行した結果です。すべて想定どおりです。

| # | 操作 | 結果 |
|---|---|---|
| 1 | テナント未設定で `documents` を `SELECT` | 0 件 |
| 2 | `Tenant A` で `SELECT` | `Document A` だけが 1 件見える |
| 3 | `Tenant A` で `Tenant B` の行を `UPDATE` | 0 件 |
| 4 | `Tenant A` で `Tenant B` の行を `DELETE` | 0 件 |
| 5 | `Tenant A` のコンテキストで `Tenant B` の行を `INSERT` | RLS 違反 |
| 6 | `Tenant A` の行の `tenant_id` を `Tenant B` へ変更 | RLS 違反 |
| 7 | `Tenant A` の行の作成者に `Tenant B` だけのユーザーを指定 | 外部キー違反 |
| 8 | `Tenant A` の行を `INSERT` / `UPDATE` / `DELETE` | すべて成功し、`UPDATE` と `DELETE` は各 1 件 |
| 9 | `Tenant B` で `SELECT` | `Document B` だけが 1 件見える |
| 10 | 不正なテナント ID を設定 | UUID 変換エラー |
| 11 | `ROLLBACK` 後に設定値を確認 | トランザクション前の未設定状態に戻る |
| 12 | `COMMIT` 後に設定値を確認 | トランザクション前の未設定状態に戻る |

シードでは異なるテナントで同じユーザー ID、ユーザー名、ドキュメント ID を使用しています。
2 と 9 は、同じドキュメント ID の行がそれぞれのテナントだけから見えることも確認します。

実行手順：

```sh
createdb -h pgsql -U postgres demo_authz_isolation
psql -X -h pgsql -U postgres -d demo_authz_isolation -v ON_ERROR_STOP=1 -f sql/01_role.sql
psql -X -h pgsql -U postgres -d demo_authz_isolation -v ON_ERROR_STOP=1 -f sql/02_tenant-isolation-schema.sql
psql -X -h pgsql -U postgres -d demo_authz_isolation -v ON_ERROR_STOP=1 -f sql/03_seed.sql
psql -X -h pgsql -U postgres -d demo_authz_isolation -v ON_ERROR_STOP=1 -f sql/04_tests.sql
```

## 未決事項

- **テナントコンテキストの真正性**：`app.tenant_id` は認証情報ではないため、認証済みのテナントをどの層から
  受け取り、SQL で任意に変更できないようにするか。
- **ユーザーとテナントの対応**：ユーザーがテナントに所属していることをアプリケーションだけで検証するか、
  DB 側でも `app.user_id` などを使って検証するか。また、同一テナント内の操作権限をどの方式で表現するか。
- **管理・横断操作の境界**：`app_owner` やスーパーユーザーを使う管理処理、バックアップ、テナント横断集計、
  テナント間共有をどのロール・経路・監査方法で行うか。
- **ID と外部連携**：外部システムとの連携でグローバルな公開 ID や外部 ID が必要な場合、
  どの値を API・メッセージ・キャッシュのキーに使うか。
- **制約エラーと情報漏洩**：一意制約、外部キー、処理時間、件数などから他テナントのデータを推測できるか、
  API では存在しないリソースと権限がないリソースを同じ応答へ統一するか。
- **インデックスと性能**：実際のクエリ、データ量、並び順に対して `EXPLAIN (ANALYZE, BUFFERS)` を実行し、
  `documents(tenant_id, created_by)` などの追加インデックスを採用するか。

これらは要件や運用環境によって変わるため、別の構成も含めて検証が必要です。
