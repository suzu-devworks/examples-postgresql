# テナント分離を前提としたテナント内 RBAC

複数テナントが同じ PostgreSQL データベースを利用する場合に、行レベルセキュリティ
（Row-Level Security、RLS）でテナントごとのデータを分離する方法を検討します。

このサンプルでは、
[テナント分離のサンプル](../tenant-isolation/README.md)で構成した環境にロールベースアクセス制御（RBAC）を追加します。

アプリケーション固有のロールと権限は PostgreSQL のテーブルで管理します。
ユーザーに割り当てたロールに応じて、現在のテナント内で各テーブルに対して実行できる CRUD を制御するのが目的です。
PostgreSQL のロールは、共有する DB 用ロールとして `app_owner` と `app_runtime` を使用します。
ユーザーごとに PostgreSQL のロールは作成しません。

テナント境界は前提となるサンプルが提供します。
この README ではテナント分離を再定義せず、テナント越境やテナント間共有も扱いません。

## 基本方針

RBAC 層には次の機能を求めます。

- 共有の `app_runtime` 接続ロールを使用する
- アプリケーション固有のロールと権限を PostgreSQL のテーブルで管理する
- 1 ユーザーに複数ロールを割り当て、権限を `OR` で合算する
- `document.read` や `document.update` のように操作単位の権限を定義する
- テナント固有のテーブルごとに操作別の RLS ポリシーを設定する
- テナントまたはユーザーのコンテキストが未設定なら権限を持たない

前提となるテナント分離がテナント境界を強制し、RBAC はその境界内で利用可能な操作だけを絞り込みます。

### 対象範囲

このサンプルが扱う内容は次のとおりです。

- サンプルテーブルに対する `SELECT`、`INSERT`、`UPDATE`、`DELETE` の認可
- アプリケーションロールの割り当てと解除
- RLS ポリシーとは別に管理する権限データ
- トランザクション単位で設定する `app.tenant_id` と `app.user_id`
- RLS ポリシーから呼び出す `SECURITY DEFINER` の権限判定関数
- `documents.created_by` を所有者として追加権限を付与する設計

このサンプルでは次の内容を扱いません。

- テナント越境、テナント間共有、テナントの探索
- ユーザー認証、パスワード管理、ユーザーごとの PostgreSQL ロール
- ReBAC や ABAC
- 拒否権限、ロール階層、一時的なロール付与
- ユーザー、ロール、権限、割り当てを管理する UI や API
- 列単位の認可

### 前提となるテナント分離

[テナント分離のサンプル](../tenant-isolation/README.md)を前提とします。
このディレクトリの `01_role.sql` と `02_tenant-isolation-schema.sql` は、
前提となるロールとスキーマへのシンボリックリンクです。
`04_seed.sql` には前提のシードと RBAC の追加シードをまとめています。
別のファイルへコピーして準備する必要はありません。

RBAC サンプルは、次の構成が存在する前提です。

- 共有する `app_owner` と `app_runtime` の PostgreSQL ロール
- `app` スキーマ
- `tenants`、`users`、`documents` テーブル
- `app.get_current_tenant_id()` 関数
- テナント ID を含む複合キーと外部キー
- テナント固有テーブルの `RESTRICTIVE` テナントポリシー
- トランザクション単位の `app.tenant_id` 設定

前提のサンプルでは、テナント分離を単独で確認できるように、
テナント内ではすべての対象操作を許可する広い `PERMISSIVE` ポリシーを用意しています。
RBAC を設定するときは、次の広いポリシーを削除または置き換えます。

| テーブル | 前提のサンプルで作成する広いポリシー | RBAC での扱い |
|---|---|---|
| `users` | `SELECT` 用の `users_tenant_access` | `users_select` に置き換える |
| `documents` | すべての操作を許可する `documents_tenant_access` | 操作ごとのポリシーに置き換える |

広い `PERMISSIVE` ポリシーを残してはいけません。
PostgreSQL は適用対象の `PERMISSIVE` ポリシーを `OR` で結合するため、
`USING (true)` や `WITH CHECK (true)` が残ると RBAC の制限を迂回できます。

`RESTRICTIVE` のテナントポリシーは変更しません。
ここで示す RBAC の設計には、テナント分離側の修正は必要ありません。

## 検討した方式

| 方式 | メリット | デメリット | 判断 |
|---|---|---|---|
| ユーザーごとに PostgreSQL ロールを作る | `GRANT` と PostgreSQL ロールの機能をそのまま使える | ユーザー数に応じてロールと接続管理が増える。コネクションプールと相性が悪い | 採用しない |
| アプリケーションだけで RBAC を判定する | 業務要件に合わせて柔軟に実装できる | 条件の付け忘れや、管理処理など別の SQL 経路からの操作を DB 側で防げない | 単独では採用しない |
| RLS ポリシーにロール名を直接記述する | ポリシーだけで判定でき、構成が単純になる | ロールの権限を変更するたびにポリシー変更が必要になる | 採用しない |
| ロール・権限テーブルを RLS の判定に使う | 共有 DB ロールを維持しながら、権限変更をデータで表現できる。操作ごとの条件を DB 側でも強制できる | 権限データ、判定関数、ポリシーの管理が増える | 今回採用 |

### ユーザーごとに PostgreSQL ロールを作る

PostgreSQL のロールと `GRANT` だけでユーザーを管理する方式です。
標準のロール機能を利用できますが、ユーザー数に応じて DB ロールを増やす必要があります。

Web アプリケーションは通常、共通の接続ロールとコネクションプールを使用します。
ユーザーごとの DB ロールに切り替える設計では接続管理が複雑になるため、このサンプルでは採用しません。

### アプリケーションだけで RBAC を判定する

アプリケーションが認証済みユーザーのロールと権限を取得し、実行前に操作可否を判定する方式です。
業務要件に合わせた判定を実装しやすい一方、アプリケーションから実行されるすべての SQL 経路に
同じ判定を組み込む必要があります。

条件の付け忘れや、管理処理など別経路からの SQL 実行を DB 側では防げません。
アプリケーション側の判定は併用しますが、RBAC の唯一の防御にはしません。

### RLS ポリシーにロール名を直接記述する

`admin` や `editor` などのロール名を RLS ポリシーへ直接記述する方式です。
ロール数が少なく変更がない場合は単純ですが、ロールに含める権限を変更するたびにポリシーの修正が必要です。

同じ操作権限を共有するロールを追加した場合も、各ポリシーへロール名を追加しなければなりません。
ロールの構成と RLS ポリシーの定義が密接に結び付くため、このサンプルでは採用しません。

### ロール・権限テーブルを RLS の判定に使う

ロール、権限、対応関係、ユーザーへの割り当てをテーブルで管理し、
RLS ポリシーは操作に必要な権限名を判定する方式です。
ロールに含める権限は `role_permissions` のデータ変更で表現でき、
ポリシーは `document.read` などの安定した権限名だけを参照します。

テナント分離は前提サンプルの `RESTRICTIVE` ポリシーが維持し、
同一テナント内の操作権限を `PERMISSIVE` の RBAC ポリシーが決定します。

実際の操作可否は、次の 3 つをすべて満たすかで決まります。

```text
SQL コマンドに対する DB 権限
AND RESTRICTIVE RLS ポリシーによるテナント境界
AND 対象コマンドに対応する PERMISSIVE RBAC ポリシー
```

DB 権限と RLS ポリシーは、それぞれ別の役割を持ちます。

- `GRANT` は、`app_runtime` がテーブルに対して SQL コマンドを実行できるかを決めます。
- テナントポリシーは、どのテナントの行を操作対象にできるかを決めます。
- RBAC ポリシーは、そのテナント内のどの操作を現在のユーザーに許可するかを決めます。

RBAC の権限があっても SQL コマンドの権限は自動的に付与されません。
また、SQL 権限があっても RLS を迂回できません。

## データモデルとキー

ここで扱うロールは、PostgreSQL のロールではなくアプリケーション固有のデータです。

```mermaid
erDiagram
    users ||--o{ user_roles : "is assigned"
    roles ||--o{ user_roles : "is granted"
    roles ||--o{ role_permissions : "contains"
    permissions ||--o{ role_permissions : "belongs to"

    roles {
        uuid id PK
        text name UK
    }

    permissions {
        uuid id PK
        text name UK
    }

    role_permissions {
        uuid role_id PK, FK
        uuid permission_id PK, FK
    }

    user_roles {
        uuid tenant_id PK, FK
        uuid user_id PK, FK
        uuid role_id PK, FK
    }
```

| テーブル | 範囲 | 用途 |
|---|---|---|
| `roles` | 共通 | アプリケーションロールを定義する |
| `permissions` | 共通 | 安定した権限名を定義する |
| `role_permissions` | 共通 | ロールと権限を対応付ける |
| `user_roles` | テナント固有 | ユーザーにロールを割り当てる |

1 ユーザーに複数のロールを割り当てられます。
いずれかのロールに対象の権限が含まれていれば、その権限を持つものとします。
拒否権限は設けないため、権限は追加される方向だけで合算します。

### 権限名

ポリシーはロール名ではなく、安定した権限名を参照します。
これにより、`role_permissions` を変更すれば RLS ポリシーを書き換えずにロールの権限内容を変更できます。

このサンプルでは対象テーブルが少ないため、`document.read` のように
ドメイン名とテーブル操作を組み合わせた権限名にしています。
これは RBAC の仕組みを確認するための単純な粒度です。
実際のアプリケーションでは、データベースのテーブル構造ではなく、
業務上のドメイン境界、ユースケース、またはユーザーが実行する操作を基準に権限を設計します。

たとえば、文書ドメインの中で公開・承認・共有・アーカイブなどの責務が異なる場合は、
`document.publish` や `document.approve` のような権限名を検討します。
内部テーブルを正規化・分割しても同じ業務操作の権限名を維持でき、
複数テーブルをまたぐ操作では権限を個別の SQL コマンドではなくユースケース単位で定義できます。
一方、権限を細かくしすぎるとロール割り当てとポリシーの管理が複雑になるため、
認可判断が必要な実際の境界に合わせます。

| 権限 | 許可する操作 |
|---|---|
| `document.read` | `documents` の `SELECT` |
| `document.create` | `documents` の `INSERT` |
| `document.update` | `documents` の `UPDATE` |
| `document.delete` | `documents` の `DELETE` |
| `user.read` | `users` の `SELECT` |
| `user.role.read` | 現在のテナント内にあるすべてのロール割り当ての参照 |
| `user.role.assign` | 他ユーザーへのロールの追加と解除 |

シードデータでは、次のアプリケーションロールを定義します。

| ロール | 権限 |
|---|---|
| `reader` | `document.read` |
| `editor` | `document.read`、`document.create`、`document.update` |
| `admin` | サンプルの全権限 |

自分のロール割り当てを参照する場合は `user.role.read` を必要としません。
`user.role.assign` は他ユーザーの割り当てだけを変更でき、実行ユーザー自身の割り当ては変更できません。
したがって、`admin` は他ユーザーに `admin` を付与できますが、
自身のロール割り当てはこのポリシーから変更できません。

## RLS ポリシー

### テーブル単位の CRUD 制御

このサンプルでは、PostgreSQL の DB 権限と RLS ポリシーを組み合わせて CRUD を制御します。

| テーブル | `SELECT` | `INSERT` | `UPDATE` | `DELETE` |
|---|---|---|---|---|
| `tenants` | `app_runtime` に権限なし | なし | なし | なし |
| `users` | `user.read` | なし | なし | なし |
| `documents` | `document.read`、または所有者 | `document.create`、または所有者 | `document.update`、または所有者 | `document.delete`、または所有者 |
| `roles` | SQL の `SELECT` 権限 | なし | なし | なし |
| `permissions` | SQL の `SELECT` 権限 | なし | なし | なし |
| `role_permissions` | SQL の `SELECT` 権限 | なし | なし | なし |
| `user_roles` | 自分の割り当て、または `user.role.read` | `user.role.assign` かつ他ユーザー | なし | `user.role.assign` かつ他ユーザー |

各操作に対応するポリシーは次のとおりです。

| ポリシー | 動作 |
|---|---|
| `documents_select` | `USING` で `app.has_permission('document.read')` を確認する |
| `documents_insert` | `WITH CHECK` で `app.has_permission('document.create')` を確認する |
| `documents_update` | `USING` と `WITH CHECK` の両方で `document.update` を確認する |
| `documents_delete` | `USING` で `document.delete` を確認する |
| `documents_owner_access` | `created_by` が現在のユーザーと一致する行のすべての操作を許可する |
| `users_select` | `USING` で `user.read` を確認する |
| `user_roles_select` | 自分の割り当て、または `user.role.read` を許可する |
| `user_roles_insert` | `user.role.assign` があり、対象が他ユーザーなら許可する |
| `user_roles_delete` | `user.role.assign` があり、対象が他ユーザーなら許可する |

`documents` の CRUD ポリシーは次のとおりです。
前提の `RESTRICTIVE` テナントポリシーは残し、テナント内のすべてを許可する
`documents_tenant_access` だけを削除して RBAC の `PERMISSIVE` ポリシーへ置き換えます。

```sql
DROP POLICY documents_tenant_access ON app.documents;

CREATE POLICY documents_select
ON app.documents
AS PERMISSIVE
FOR SELECT
TO app_runtime
USING (app.has_permission('document.read'));

CREATE POLICY documents_insert
ON app.documents
AS PERMISSIVE
FOR INSERT
TO app_runtime
WITH CHECK (app.has_permission('document.create'));

CREATE POLICY documents_update
ON app.documents
AS PERMISSIVE
FOR UPDATE
TO app_runtime
USING (app.has_permission('document.update'))
WITH CHECK (app.has_permission('document.update'));

CREATE POLICY documents_delete
ON app.documents
AS PERMISSIVE
FOR DELETE
TO app_runtime
USING (app.has_permission('document.delete'));

CREATE POLICY documents_owner_access
ON app.documents
AS PERMISSIVE
FOR ALL
TO app_runtime
USING (created_by = app.get_current_user_id())
WITH CHECK (created_by = app.get_current_user_id());
```

`documents.created_by` は、現在のユーザーが対象行の所有者かを判定するために使用します。
所有者は操作別の RBAC 権限がなくても、自分の行に対する CRUD が許可されます。
RBAC と所有者判定は別々の `PERMISSIVE` ポリシーとして `OR` で合成されます。
既存行の参照、更新後の値、挿入値の判定は、
前提のサンプルで扱う PostgreSQL の `USING` と `WITH CHECK` の挙動に従います。

ロール割り当ての変更は `INSERT` と `DELETE` だけで表現します。
`app_runtime` には `user_roles` の `UPDATE` 権限を付与しないため、
対象ユーザーとロールを 1 文で変更するためのポリシーを別途設ける必要がありません。

### 権限判定

`app.has_permission(text)` は、次の関係をたどって要求された権限が存在するかを確認します。

```text
user_roles -> role_permissions -> permissions
```

`user_roles` は `app.get_current_tenant_id()` と `app.get_current_user_id()` の両方で絞り込みます。
`EXISTS` を使い、割り当てられたロールのいずれかに要求された権限があれば `true` を返します。

```sql
CREATE FUNCTION app.get_current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(current_setting('app.user_id', true), '')::uuid;
$function$;

CREATE FUNCTION app.has_permission(p_permission_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, app
AS $function$
    SELECT EXISTS
    (
        SELECT 1
        FROM app.user_roles AS ur
        INNER JOIN app.role_permissions AS rp ON rp.role_id = ur.role_id
        INNER JOIN app.permissions AS p ON p.id = rp.permission_id
        WHERE ur.tenant_id = app.get_current_tenant_id()
          AND ur.user_id = app.get_current_user_id()
          AND p.name = p_permission_name
    );
$function$;
```

`user_roles` の `SELECT` ポリシーからこの関数を呼び出すため、
関数が `app_runtime` の権限で同じテーブルを参照すると、同じポリシーを再帰的に評価する可能性があります。
そのため、検討中の SQL では `app.has_permission(text)` を `SECURITY DEFINER` とし、
所有者を `app_owner` に設定しています。

この方式は、次の条件に依存します。

| 条件 | 目的 |
|---|---|
| `app_owner` が `user_roles` を所有する | `SECURITY DEFINER` 関数が所有者権限で割り当てを参照し、`user_roles` のポリシーを再帰的に評価せずに権限を判定できるようにする |
| `user_roles` では RLS を有効にするが、`FORCE ROW LEVEL SECURITY` は設定しない | 通常の `app_runtime` には RLS を適用しつつ、所有者として実行される権限判定関数には全割り当てを参照させる |
| `app_runtime` はテーブル所有者ではなく、`BYPASSRLS` も持たない | アプリケーション接続が関数を経由せずに RLS を迂回して `user_roles` を直接参照できないようにする |
| 関数の `search_path` を固定する | `SECURITY DEFINER` で実行中の名前解決を呼び出し元の環境に依存させず、別スキーマの同名オブジェクトを使われないようにする |
| 関数内でオブジェクト名をスキーマ修飾する | 固定した `search_path` に加えて参照先を明示し、意図しない関数・テーブルへ解決される経路を減らす |
| `PUBLIC` から関数の `EXECUTE` 権限を剥奪する | 所有者権限で割り当てを参照できる関数を、権限を明示していない DB ロールから実行できないようにする |
| `app_runtime` に `EXECUTE` 権限を明示的に付与する | RLS ポリシーから権限判定を実行するために必要なロールだけへ呼び出しを限定する |

`SECURITY DEFINER` 自体が RLS を迂回するわけではありません。
この例では、関数所有者が `user_roles` の所有者であり、そのテーブルに `FORCE RLS` がないため、
関数から割り当てを参照できます。
所有者や `FORCE RLS` の構成を変更する場合は、権限判定方法も再検討する必要があります。

## DB ロールと接続コンテキスト

前提のテナント分離サンプルと同じ `app_owner` と `app_runtime` を使用します。
ユーザーごとの PostgreSQL ロールは作成しません。

テナント分離のサンプルでは、トランザクション開始時に `app.tenant_id` を設定します。
RBAC では、同じトランザクション内でさらに `app.user_id` を設定します。

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id = '10000000-0000-0000-0000-000000000001';

-- Application statements run here.

COMMIT;
```

権限判定関数は両方の値を使用します。
ユーザー ID が未設定の場合や、テナントとユーザーの組み合わせに対応するロール割り当てがない場合は、
RBAC の権限を持たないものとして扱います。

`SET LOCAL` は値の有効期間を制御しますが、その値の真正性は保証しません。
認証済みのコンテキスト値を正しく設定する責任はアプリケーションにあります。
コネクションプールとカスタム設定の信頼境界は、前提のテナント分離サンプルで説明しています。

## キー設計の検討

`tenants`、`users`、`documents` のキー設計は、
[テナント分離のサンプル](../tenant-isolation/README.md#キー設計の検討)をそのまま使用します。
RBAC で追加するキーは、次の構成です。

- `user_roles` の主キーは `(tenant_id, user_id, role_id)` とする
- `(tenant_id, user_id)` から `users` の複合主キーを参照する
- `role_id` から共通の `roles` を参照する
- `role_permissions` の主キーは `(role_id, permission_id)` とする
- ロール名と権限名はそれぞれ共通マスタ内で一意にする

`user_roles` はテナント ID を持つため、ユーザーへの割り当てが同じテナント内の
`users` を参照することを外部キーで保証できます。
ロールと権限の定義は共通ですが、ユーザーへの割り当てはテナント固有です。

## インデックスの検討

権限判定は、次の主キー関係を使う存在確認です。

```text
user_roles (tenant_id, user_id, role_id)
role_permissions (role_id, permission_id)
permissions (name)
```

`EXISTS` は存在確認の意図を表現し、最初の一致で探索を終了できますが、
`JOIN` や集計より常に高速とは限りません。
実データを用いて、インデックスの利用状況、関数の呼び出し回数、`InitPlan`、対象行数を
`EXPLAIN (ANALYZE, BUFFERS)` で確認します。

逆引きインデックスは、読み取り性能への効果と書き込みコストを測定して必要なものだけを残します。
`EXPLAIN ANALYZE` はクエリを実際に実行するため、
更新系の確認はトランザクション内で実行し、`ROLLBACK` してください。

## データ所有者のアクセス

この節では、データ所有者が所有する行に限り、ロールの権限に関係なく CRUD を実行できる構成を扱います。
したがって、この設計ではロールの付与・解除や `document.delete` 権限の有無だけでは、
所有者の削除可否を変えられません。
ここでの「所有者」は `documents.created_by` が現在のユーザー ID と一致するユーザーと定義します。
`created_by` を所有者として使うのは検討を単純にするためであり、作成者と所有者を別の概念として扱う場合は
`owner_user_id` などを別に設けます。

所有者による許可は、次のように RBAC と加算します。

```text
テナント境界
AND
(
  操作に必要な RBAC 権限
  OR
  対象行の所有者
)
```

テナント境界は引き続き `RESTRICTIVE` ポリシーで必須とします。
所有者による許可を `RESTRICTIVE` にすると、所有者でない行に対する `admin` などのロール権限まで
制限してしまうため、所有者の条件も `PERMISSIVE` とします。

現行の SQL では、操作別 RBAC ポリシーに加えて次の所有者ポリシーを設定します。

```sql
CREATE POLICY documents_owner_access
ON app.documents
AS PERMISSIVE
FOR ALL
TO app_runtime
USING (created_by = app.get_current_user_id())
WITH CHECK (created_by = app.get_current_user_id());
```

このポリシーにより、`SELECT`、`INSERT`、`UPDATE`、`DELETE` は
いずれも現在のユーザーが所有者であれば許可されます。
ロールが必要な権限を持たなくても、所有者であることを理由に操作できます。
所有者ポリシーと操作別の RBAC ポリシーは `OR` で合成されるため、
「所有者である」または「操作権限を持つ」のどちらかを満たせば許可されます。

### ロールとの関係

所有者による許可はロール権限より優先されるのではなく、アクセス可能な条件を追加する扱いです。
したがって、次の結果になります。

| 条件 | 権限がある場合 | 所有者の場合 |
|---|---|---|
| 自分が所有する行を参照 | RBAC に必要な権限があれば許可 | `document.read` がなくても許可 |
| 自分が所有する行を作成 | `document.create` があれば任意の同一テナントの作成者を指定して許可 | `document.create` がなくても、挿入後の所有者が自分なら許可 |
| 自分が所有する行を更新 | `document.update` があれば許可 | `document.update` がなくても許可 |
| 自分が所有する行を削除 | `document.delete` があれば許可 | `document.delete` がなくても許可 |
| 他ユーザーが所有する行 | 操作別の RBAC 権限が必要 | 所有者ではないため許可を追加しない |

`reader` のロールを解除しても、自分が所有する行の CRUD は維持されます。
したがって、所有者を無条件に CRUD 許可する設計では、削除権限はロールの追加・解除だけでは失われません。
削除できなくなる主なケースは、次のいずれかです。

- 所有者が別ユーザーへ変更され、削除に必要な RBAC 権限も持たない
- `app.tenant_id` または `app.user_id` が未設定、または行と一致しない
- 利用停止や行のロックを判定する `RESTRICTIVE` ポリシーを追加し、その必須条件を満たさない
- `app_runtime` から `DELETE` の SQL 権限を剥奪する
- 対象テーブルへ所有者例外を適用しない設計へ変更する

これらと、外部キーやトリガーによる削除失敗は区別します。
後者は RLS 上の許可があっても、データ操作そのものが完了しないケースです。

同様に、利用停止や権限停止などを所有者アクセスより優先させる「拒否」ルールはありません。
そのような停止条件が必要な場合は、利用停止ユーザーでは必ず偽になる
`RESTRICTIVE` ポリシーや認証時の接続拒否を別に設ける必要があります。

### 検討事項

| 観点 | 検討内容 |
|---|---|
| 適用対象 | 現在の構成で所有者を定義できるのは `documents.created_by` のみです。`users`、`user_roles`、共通マスタへ同じ規則を適用するかをテーブルごとに決める必要があります |
| 作成者と所有者 | `created_by` は履歴上の作成者を表す名前です。所有者変更が要件にある場合は、監査用の `created_by` と現在の所有者を別カラムへ分けます |
| `INSERT` | `created_by = app.get_current_user_id()` の `WITH CHECK` が必要です。所有者を任意に設定できると、作成時に他ユーザーの所有権を付与できます |
| `UPDATE` の `USING` | 更新前の所有者が現在のユーザーなら、自分の行を更新候補にできます。RBAC 権限がない場合、他ユーザーの行は更新対象になりません |
| `UPDATE` の `WITH CHECK` | 更新後も自分が所有者である必要があります。所有者変更の権限を別途認めない限り、所有者自身による譲渡は拒否します |
| 所有者の変更 | すべての所有者変更を禁止するか、`admin` などの管理権限を持つ場合だけ許可するかを決めます。所有者カラムへの `UPDATE` 権限を列単位で制限する方法も必要です |
| `DELETE` | 所有者はロール権限なしで自分の行を削除できます。業務上削除禁止、論理削除、承認が必要なら所有者例外とは別の制約を設けます |
| `user_roles` | `user_roles` の行を所有者アクセスとして扱うと、自分のロール割り当てを追加できる自己権限昇格になる可能性があります。この例では所有者例外を適用しません |
| ロールの失効 | 所有者アクセスを残すため、ロール削除だけでは自分の行へのアクセスを停止できません。利用停止や全操作停止には別の必須条件が必要です |
| テナント境界 | 所有者ポリシーはテナントポリシーの代わりではなく、`RESTRICTIVE` のテナント条件と必ず `AND` で組み合わせます |
| SQL 権限 | RLS で所有者を許可しても、`app_runtime` に対象の SQL コマンド権限がなければ操作できません。無制限な CRUD とするなら既存の `SELECT`、`INSERT`、`UPDATE`、`DELETE` を維持します |
| `RETURNING` と `SELECT` | `UPDATE` や `DELETE` で `RETURNING` された行を参照するには、所有者でも対応する `SELECT` ポリシーが必要です。`documents_owner_access` はその `SELECT` も含めます |
| コンテキストの真正性 | `app.user_id` を任意に変更できる場合、任意の所有者になりすませます。認証済みのコンテキストを正しく設定することは所有者制御の前提です |
| 外部キーとユーザー削除 | 所有者のユーザーが削除された場合、外部キー、移管、論理削除のいずれで行を維持するかを決めます |
| 性能 | `created_by` による所有者検索をよく行う場合、`documents(tenant_id, created_by)` が利用されるかを実測して判断します |

### 所有者アクセスのテスト項目

`05_tests.sql` では、少なくとも次を確認します。

- `reader` などのロールは、自分が所有しない行に対して従来の権限だけを持つ
- ロールを持たないユーザーでも、自分が所有する行だけは参照・作成・更新・削除できる
- 所有者は `document.read`、`document.create`、`document.update`、`document.delete` がなくても
  自分の行を参照・更新・削除できる
- 所有者は `created_by` に自分を指定した行だけを挿入できる
- 所有者が他ユーザーの行を更新・削除できない
- `UPDATE` 後に所有者を他ユーザーへ変更する操作が、想定したロール以外では拒否される
- 同じユーザー ID を別テナントで使っている場合も、所有者判定だけでテナント境界を越えない
- `admin` は所有者でない同一テナントの行も RBAC 権限で操作できる
- `user_roles` から自分自身のロールを追加できず、所有者アクセスによって権限昇格しない

所有者ポリシーは現在の SQL に適用済みです。
作成者と所有者を分離するか、所有権を譲渡できる対象と経路をどうするかは未決事項として残します。

## テストデータと期待権限

シードデータは同一テナント内の次の 4 ユーザーを使用します。

| ユーザー | ロール |
|---|---|
| Alice | `admin` |
| Bob | `reader` |
| Carol | `reader` + `editor` |
| Eve | なし |

### ドキュメント操作

| 操作 | Alice | Bob | Carol | Eve |
|---|---|---|---|---|
| `SELECT` | 同一テナント全件 | 同一テナント全件 | 同一テナント全件 | 自分の所有行だけ |
| `INSERT` | 同一テナント内で許可 | 自分を所有者とする行だけ | 同一テナント内で許可 | 自分を所有者とする行だけ |
| `UPDATE` | 同一テナント全件 | 自分の所有行だけ | 同一テナント全件 | 自分の所有行だけ |
| `DELETE` | 同一テナント全件 | 自分の所有行だけ | 自分の所有行だけ | 自分の所有行だけ |

これらの結果は、`app.tenant_id` で選択した同一テナント内だけに適用します。
テナント越境の動作は、この RBAC サンプルではなく前提のテナント分離サンプルで確認します。

### ロール割り当て

| 操作 | 期待結果 |
|---|---|
| Alice が Bob にロールを付与する | 許可 |
| Alice が Bob のロールを解除する | 許可 |
| Alice が他ユーザーに `admin` を付与する | 許可 |
| Alice が自身のロールを追加・解除する | 拒否 |
| Bob が他ユーザーのロールを追加・解除する | 拒否 |
| Bob が自身の割り当てを参照する | 許可 |
| Bob が他ユーザーの割り当てを参照する | 拒否 |
| Alice が現在のテナント内の全割り当てを参照する | 許可 |

### コンテキストとコマンドの結果

| 状態 | 期待結果 |
|---|---|
| `app.user_id` が未設定 | RBAC 権限判定は `false` で、所有者判定にも一致しない |
| 対応するロール割り当てがない | RBAC 権限判定は `false` だが、自分が所有する行には所有者権限がある |
| 未定義の権限名 | 権限判定は `false` |
| コンテキスト値が不正な UUID | UUID 変換エラー |
| `INSERT` が許可されない | RLS の `WITH CHECK` エラー |
| `USING` で `UPDATE` または `DELETE` の対象が見えない | 対象 0 件 |
| `COMMIT` または `ROLLBACK` 後 | トランザクション前のコンテキストに戻る |

アプリケーションでは、成功した対象 0 件と認可エラーを区別する必要があります。
また、`RETURNING` や参照列によっては対応する `SELECT` 権限とポリシーも必要です。
拒否されたコマンドがすべて同じ結果になるとは仮定せず、実際にアプリケーションが使用する SQL を確認します。

DB の詳細なエラー内容は、外部 API のクライアントへそのまま返さないでください。

## 動作確認結果

[`05_tests.sql`](./sql/05_tests.sql) を実行した結果です。すべて想定どおりです。

| # | 操作 | 結果 |
|---|---|---|
| 1 | テナント ID とユーザー ID を両方未設定、またはユーザー ID だけ設定して文書を参照 | RBAC 権限は `false` となり、`documents` は 0 件 |
| 2 | Alice（`admin`）でユーザー、ロール割り当て、Bob 所有の文書を操作し、`Tenant B` の文書も参照 | 同一テナント内ではすべて成功。未定義権限は `false`、`Tenant B` の文書は 0 件 |
| 3 | Bob（`reader`）で文書と自分のロール割り当てを操作 | `Tenant A` の文書はすべて参照可能。作成・更新・削除は自分が所有者の行だけ成功し、他人所有への変更は 0 件または RLS 違反 |
| 4 | Carol（`reader` + `editor`）で文書を操作 | 参照・作成・更新は同一テナント全体で可能。削除は所有者ポリシーに一致する自分の行だけ成功 |
| 5 | ロールなしの Eve で文書を操作 | `app.has_permission()` はすべて `false`。自分を `created_by` にした文書だけ CRUD が可能 |
| 6 | Alice で Bob への `editor`・`admin` の追加・解除と、自分のロール割り当て変更を実行 | 他ユーザーへの追加・解除は成功。自分への追加・解除は拒否または 0 件、`user_roles` の `UPDATE` は SQL 権限で拒否 |
| 7 | ユーザー ID を未設定、不正な UUID、存在しない UUID にして権限判定と文書参照を実行 | 未設定・存在しない ID は権限 `false`、文書 0 件。不正な UUID は変換エラー |
| 8 | `SET LOCAL` のコンテキストを `ROLLBACK` 後に確認 | 次のトランザクションで `app.tenant_id` と `app.user_id` は未設定 |
| 9 | `SET LOCAL` のコンテキストを `COMMIT` 後に同じ接続で確認 | 次のトランザクションで `app.tenant_id` と `app.user_id` は未設定 |

実行方法：

```sh
createdb -h pgsql -U postgres demo_authz_rbac
psql -X -h pgsql -U postgres -d demo_authz_rbac -v ON_ERROR_STOP=1 -f sql/01_role.sql
psql -X -h pgsql -U postgres -d demo_authz_rbac -v ON_ERROR_STOP=1 -f sql/02_tenant-isolation-schema.sql
psql -X -h pgsql -U postgres -d demo_authz_rbac -v ON_ERROR_STOP=1 -f sql/03_tenant-rbac-schema.sql
psql -X -h pgsql -U postgres -d demo_authz_rbac -v ON_ERROR_STOP=1 -f sql/04_seed.sql
psql -X -h pgsql -U postgres -d demo_authz_rbac -v ON_ERROR_STOP=1 -f sql/05_tests.sql
```

`01_role.sql` と `02_tenant-isolation-schema.sql` はテナント分離のファイルのシンボリックリンクになっています。

## 未決事項

- 現在 `documents.created_by` で表している所有者を、`owner_user_id` と分離するか
- `document.update` を持つロールが `created_by` まで変更できる現行構成に対し、
  所有権変更を禁止するか、列権限または `document.owner.transfer` で分離するか
- 利用停止や全操作停止を所有者アクセスより優先させる方法
- PostgreSQL 19.0 で確認したほか、正式に対応する PostgreSQL のバージョン範囲
- 実データに対するインデックスと権限判定方式の性能

これらは要件や運用環境によって変わるため、別の構成も含めて検証が必要です。
