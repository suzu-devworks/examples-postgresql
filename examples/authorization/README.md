# PostgreSQL RLSを使った認可パターン

PostgreSQLの行レベルセキュリティ（RLS）を使ったマルチテナント環境の認可方式を検討しています。

| パターン | 内容 | 状況 |
|---|---|---|
| [テナント分離](./tenant-isolation/README.md) | テナントごとにデータを分離する | SQL例あり |
| [テナント内RBAC](./tenant-rbac/README.md) | テナント分離にロールベースの操作権限を組み合わせる | 旧SQL例を整理中 |
| [テナント間共有](./tenant-shared/README.md) | 特定のデータを他テナントと共有する | 検討中 |
| [ReBAC](./rebac/README.md) | 関係に基づくアクセス制御を検討する | SQL例あり |

## 振り分け待ちの初期検討記録

以下は複数のパターンにまたがる初期の記録です。記載やSQLには誤り・未検証の前提があり、実行用ではありません。たとえばUPDATEの`WITH CHECK`を省略すると`USING`が代用され、関数の1回評価も保証されません。SQLにはポリシー名の重複や列名の誤記も含まれます。

### PostgreSQL + RLS によるRBAC、ReBACK, マルチテナント

PostgreSQLの行レベルセキュリティ（Row-Level Security, RLS）を活用したアクセス制御のサンプルです。
次の３つをどう実現するか検討した内容をまとめています。

- ロールベースアクセス制御（RBAC）による参照、更新権限
- 関係ベースアクセス制御（ReBAC）によるアクセス制御
- マルチテナント環境におけるデータ分離

前提として、Webアプリケーションが共通のDBロールで接続し、コネクションプールを利用する構成を想定しています。

#### 1. 基本方針

アプリの接続ユーザーごとにPostgreSQLのロール（CREATE ROLE）を作成する方式は取りません。
ユーザー数に比例してロールが増えて運用が重くなり、コネクションプールと相性が悪いためです。

変わりに、次の構成をとります。

1. アプリ側のロール・権限はテーブルで管理します
2. アプリは共通のDBロール１つで接続します
3. トランザクションごとに「現在のユーザー」「現在のテナント」をセッション変数で渡す
4. RLSポリシーが、そのセッション変数とロール表を付き合わせて判定する

#### 2. RBACのテーブル設計

ロールと権限を分け、対応表で結びます、ポリシーは「どのロールか」ではなく「どの権限を持つか」だけを見るので、ロール構成を変えてもオリシーの書き換えが不要になります。

```sql
CREATE TABLE roles (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE permissions (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);

CREATE TABLE role_permissions (
    role_id BIGINT NOT NULL REFERENCES roles(id),
    permission_id BIGINT NOT NULL REFERENCES permissions(id),
    PRIMARY KEY (role_id, permission_id)
);

-- 組織（テナント）単位でロールを割り当てる
CREATE TABLE user_roles (
    user_id uuid NOT NULL,
    org_id uuid NOT NULL, -- ??
    role_id BIGINT NOT NULL REFERENCES roles(id),
    PRIMARY KEY (user_id, org_id, role_id)
);
CREATE INDEX ON user_roles (user_id);
```

#### 3. 判定用の関数

```sql
CREATE FUNCTION app_current_user() RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT nullif(current_setting('app.user_id')::uuid, '')::uuid;
$$;

-- 指定した権限を持っている組織の一覧を返す
CREATE FUNCTION org_with_permission(p_perm TEXT)
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT ur.org_id
    FROM user_roles ur
    INNER JOIN role_permissions rp ON rp.role_id = ur.role_id
    INNER JOIN permissions p ON p.id = rp.permission_id
    WHERE ur.user_id = app_current_user() AND p.name = p_perm
$$;
```

設計のポイント

- `SECURITY DEFINER` は、アプリケーションロールにロール表を直接参照させないためにつけています。これにより、呼び出し元の権限ではなく関数所有者の権限でロール・権限表を参照できます。`search_path` を固定し、意図しないオブジェクトの参照を防ぎます。
- 行ごとに `org_with_permission()` を呼び出すのではなく、「組織一覧を返して IN (SELECT ...) で判定する」形にしています。こうすると関数がクエリ全体で１回だけ評価され(initPlan)、大きなテーブルで性能差が出ます。

#### 4. RLSポリシーの設定

```sql
ALTER TABLE documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE documents FORCE ROW LEVEL SECURITY; -- テーブル所有者にもRLSを適用する

CREATE POLICY documents_select ON documents
FOR SELECT
USING (
    org_id IN (SELECT org_with_permission('document:read'))
);

CREATE POLICY documents_update ON documents
FOR INSERT
WITH CHECK (
    org_id IN (SELECT org_with_permission('document:create'))
    AND owner_id = app_current_user()
);

CREATE POLICY documents_update ON documents
FOR UPDATE
USING (
    org_id IN (SELECT org_with_permission('document:update'))
)
WITH CHECK (
    org_id IN (SELECT org_with_permission('document:update'))
);

CREATE POLICY documents_delete ON documents
FOR DELETE
USING (
    org_id IN (SELECT org_with_permission('document:delete'))
);
```

`USING` と `WITH CHECK` の違い

- `USING` は既存の行を参照・更新・削除できるかを判定します。
- `WITH CHECK` は挿入後・更新後の行が条件を満たすかを判定します。

UPDATE で `WITH CHECK` を省略すると、org_id を権限のない組織へ書き換えて行を持ち出せてしまします。

また、WHERE　句で列を参照する　UPDATE/DELETE では` SELECT ポリシーを満たす必要があります。
「更新はできるが参照はできない」という設定は、意図通りに動かないことが多いです。

#### 5. DBロールとアプリからの使い方

```sql
CREATE ROLE app_owner NOLOGIN;    -- テーブル所有者（マイグレーション用）
CREATE ROLE app_user LOGIN PASSWORD '...' NOBYPASSRLS;
GRANT SELECT, INSERT, UPDATE, DELETE ON documents TO app_user;
```

アプリはトランザクションごとにセッション変数を設定します。

```sql
BEGIN;
SELECT set_config('app.user_id', '<<ユーザーのUUID>>', true);
SELECT set_config('app.tenant_id', '<<テナントのUUID>>', true);
UPDATE document SET title = '新タイトル' WHERE id = '...';
COMMIT;
```

第３引数を `true`(SET LOCAL 相当) にすると、設定はトランザクション終了時にリセットされます。

#### 6. 注意点

- RLSを素通りするロール：　スーパーユーザー、BYPASSRLSを持つロール、テーブル所有者（FORCEなしの場合）。アプリの接続にこれらを使わない。
- セッション変数は信用の前提： `app.user_id` は app_user でSQLを実行できるものなら書き換えられる。RLSは「アプリケーションが正しい値を渡す」前提の多層防御であり、アプリの認可チェックの代わりではない。
より強固にするなら、検証済みJWTのクレームから読む方法（[Supabase](https://supabase.com/)の `auth.uid()` など）があります。
- 列単位の制御はRLSの対象外： 列ごとのアクセス制御には、GRANT/REVOKE による列単位の権限設定を使います。
- ポリシーの結合規約：　PERMISSIVE（デフォルト）はOR、RESTRICTIVEはANDで結合されます。外せない条件はRESTRICTIVEポリシーに記述します。
- 動作確認：　`SET ROLE app_user;` でアプリ用ロールに切り替え、`set_config()` でユーザーIDを設定して、権限のある組織の行だけが参照・更新できることを確認します。
EXPLAIN で関数が InitPlan として１回だけ評価されることを確認します。
確認後は `RESET ROLE;` で元のロールに戻します。

#### 7. テナント分離と RBAC/ReBAC の２層構成

`tenant_id` 列によるRLSはテナント単位の壁であり、ユーザー単位の制御ではありません。
テナント内の「だれが何をできるか」は別の層として重ねます。

| 層 | ポリシー種別 | 役割 |
| --- | --- | --- |
| 1層目 | `RESTRICTIVE(AND)` | テナント分離。`tenant_id`　の一致を必須条件にする |
| 2層目 | `PERMISSIVE(OR)` | テナント内の認可。RBAC（ロール）やReBAC（所属・関係）で決める |

最終的な条件は「テナント一致」かつ「（ロールで許可または自分が作成者）」になります。
２層目をどれだけ変更しても、テナントの壁は越えられません。

```sql
-- 1層目：テナント分離（所属チェックもDB側で行う堅い版）
CREATE POLICY tenant_isolation ON documents
AS RESTRICTIVE
FOR ALL
USING (
    tenant_id = current_setting('app.tenant_id')::uuid
    AND EXISTS (
        SELECT 1
        FROM tenant_members m
        WHERE m.tenant_id = documents.tenant_id
          AND m.user_id = app_current_user()
    )
)
WITH CHECK (
    tenant_id = current_setting('app.tenant_id')::uuid
);

-- 2層目：ロールによる認可（RBAC）
CREATE POLICY documents_select_role ON documents
FOR SELECT
USING (
  EXISTS (
      SELECT 1
      FROM user_roles ur
      INNER JOIN role_permissions rp ON rp.role_id = ur.role_id
      INNER JOIN permissions p ON p.id = rp.permission_id
      WHERE ur.user_id = app_current_user()
        AND ur.oig_id = current_setting('app.tenant_id')::uuid
        AND p.name = 'document:read'
  )
);

-- 2層目：所有関係による認可(ReBAC)
CREATE POLICY documents_select_owner ON documents
FOR SELECT
USING (
    owner_id = app_current_user()
);
```

ポイント

- テナントをセッションで１つに固定すると、ロール判定が行に依存しなくなり、１回評価ですむ
- `app.tenant_id` をアプリが誤って渡すリスクへの対策は２つある。アプリ側で所属を確認してから設定する方法と、上の例のようにDB側でも所属(tenant_members)を確認する方法。複数テナントを切り替えて使うSaaSでは後者を推奨
- テナントを跨ぐ関係がある場合、tenant_id を使うテーブルには(tenant_id, ...)の複合インデックスを貼る

#### 8. そもそもデータベースを分けるべきか

テナントごとにデータベースを分けると、テナント間のデータ混在を防ぎやすくなります。
一方で、データベースの数だけ接続先やマイグレーションの管理が必要になり、運用コストが増えます。

そもそもデータベースを分けるとRLSは必要ないか

データベースを分ければテナント間の分離は強化できますが、RLSが不要になるわけではありません。
同じデータベース内でのユーザー単位の認可や、アプリのバグによる誤操作への備えとして、RLSは引き続き有効です。

データベースを分けるかどうかは、分離の強さと運用コストのバランスで判断します。

データベースを分ける場合に考慮が必要な点。

- 中央データベース： テナントを跨ぐ設定を管理するための中央データベースが必要になる
- マイグレーション： テナントごとのデータベースに対してマイグレーションを実行する仕組みが必要になる
- 一覧の取得： テナントを跨ぐ一覧を取得する場合、各データベースからデータを集約する仕組みが必要になる
- 関係データ： テナントを跨ぐ関係を管理する場合、中央データベースで管理するか、各データベースに分散したデータを集約する仕組みが必要になる
