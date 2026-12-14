# テナント間データ共有の認可設計

複数のテナントがデータを相互に作成・参照・更新しあうシステムにおいて、PostgreSQLでアクセス制御をどう設計するかを検討した内容をまとめています。

結論として、**ReBAC（関係ベースアクセス制御）**の基本形である「親オブジェクトによる権限継承」**を、PostgreSQLの行レベルセキュリティ（RLS）で実装する方法を採用候補とします。

このサンプルは、[テナント分離のサンプル](../tenant-isolation/README.md)で定義する
DB ロール、`app` スキーマ、`tenants` テーブル、現在のテナントを取得する関数を前提とします。
ReBAC の実行スクリプトでは、共通の `02_tenant-isolation-schema.sql` を先に実行し、
その後に ReBAC 固有のスキーマを追加します。

## 用語について

本資料では「ロール」という言葉が２つの意味で出てくるため、区別して表記します。

|表記|意味|
|---|---|
|DBロール| `app_owner`、`app_runtime` など、PostgreSQL の `CREATE ROLE` で作成するデータベース接続用のロール|
|アプリロール|テナントがスペースに対して持つ権限を表すロール（ `admin`、`editor`、`viewer` ）|

ここではテナント間のデータ共有する単位について「スペース( Space )」と呼びます。
これは、Slack や Google Chat のようなコミュニケーションツールにおけるチャンネルやスペースをイメージしています。

「コントラクト( Contract )」、「コラボレーション( Collaboration )」、「エクスチェンジ( Exchange )」など、「スペース」に変わる用語も検討しましたが、どれも特定の用途を連想させるため、本資料では「スペース」と呼ぶことにします。

## 背景と要件

データ連携のようなシステムで、テナントAがgclテナントBに対してデータの作成・参照・更新・削除を行う。要件は次の通り。

|テナント|許可する操作|
|---|---|
|テナントA（作成者）|作成・参照・更新・削除|
|テナントB（連携先）|作成・参照・更新（削除は不可）|
|テナントC（追加の共有先）|参照のみ|
|テナントD（無関係）|**全て不可**。データの存在も推測できないこと|

削除は作成したテナントのみ、どのテナントになにを許すかはデータごとに異なりうる。

## テナント ID による RLS の限界

マルチテナントの一般的なRLSは、各行に `tenant_id` を持たせ、`tenant_id = 現在のテナント` で行を絞る。これは
「１行は１テナントに属し、他テナントは共有しない」ことが前提で、１件のデータを複数テナントが異なる権限で扱う今回の要件は表現できない。

原因は、所有者（だれが作成したか）とアクセス権（誰が何をできるか）が同じ `tenant_id` で表現されていること。この２つを分離するのが設計の出発点である。

## 検討した方式

|方式|概要|評価|
|---|---|---|
|オブジェクト単位のACL| データ１件ごとに、許可するテナントと操作を別テーブル（アクセス制御リスト）で持つ| ACLの行数がデータ件数×共有先数に比例する。共有先の追加・削除が全件の更新になる。**不採用**|
|配列型の列にACLを持つ|行に readers uuid[]などを持たせる。|更新の競合、監査の難しさ。**不採用**|
|**ReBAC（親オブジェクトによる権限継承）をRLSで実装**|データを親オブジェクト（スペース）に所属させ、テナントはスペースに対するアプリケーションロールを持つ。データの権限はスペースから継承する|権限がスペース数×メンバー数で済むPostgreSQLだけで完結する **採用候補**|
|ReBACを外部の認可サービスで実装|Zanzibar型の認可サービス(OpenFGA、SpiceDBなど)に判定を委ねる|関係が複雑・大規模な場合向け。現時点では**不要**、将来の選択肢として「参考：外部の認可サービスによるReBAC」に記載|

## 設計の考え方

### 権限を「関係」から導く（ReBAC）

RBAC（ロールベースのアクセス制御）では、ユーザーにロールを割り当て、ロールに権限を割り当てる。
標準のRBACではロールは特定のデータに結びつかないため、「BはA社との連携では編集できるが、E社との連携では参照のみ」を直接表現できない。

ReBAC（関係ベースのアクセス制御）では、権限を**主体と対照の間の関係**から導く。
本設計では、テナント（主体）とスペース（対照）の関係を次のように記録する。

``` text
space_members
  space_id        tenant_id     role(アプリケーションロール)
  A-B連携スペース   A             admin
  A-B連携スペース   B             editor
  A-B連携スペース   C             viewer
  E-B連携スペース   E             admin
  E-B連携スペース   B             viewer
```

Bは「A-B連携スペースに対しては `editor` 」、「E-B連携スペースに対しては `viewer` 」という、対照ごとに異なる関係を持てる。
Dはどのスペースとも関係を持たないので、なにも見えない。

なお、テナントとスペースの関係だけを見れば、これはロールの割り当て範囲をリソースに限定したRBACとも説明できる（実務では「スコープ付きのロール割り当て」などと呼ばれる。（例：Azure RBACのスコープ）。本設計をReBACと呼ぶのは、「親オブジェクトによる権限継承」にある対象同士の関係による権限継承を含むためである。

### 親オブジェクトによる権限継承

権限はスペース（親オブジェクト）にだけ付与し、データ（子オブジェクト）は「どのスペースに属するか」だけを持つ。
CがデータXを参照できるかは、「XはスペースSに属する→CはSのviewer→参照できる」と、親子関係を辿って判定できる。

これはReBACの典型的なパターンで、Google Drive の「フォルダに共有すると中のファイルも見える」と同じ環境である。

この方法の利点は次の通り。

- データを産駒製しても、権限の設定は不要（スペースに属させた時点で決まる）
- Cをスペースのメンバーに追加すれば、既存・今後のデータすべてが一度に参照可能になる
- Cをメンバーから外せば、一度にすべての参照不可になり、取り消し漏れが起きない
- 権限情報の量がデータ件数に比例しないため、RLSの性能を保ちやすい

継承の例外は、こオブジェクト側の属性で判定する。今回の「削除は作成者のみ」は、参照・更新はスペースから継承しつつ、削除だけはデータの `created_by_tenant()` （所有者）で判定している。

### 認可判定の一元化（PDP）

認可の判定を行う箇所をPDP(Policy Decision Point、ポリシー判定点)と呼ぶ。
本設計では、PDPを関数 `app.find_permitted_space_ids()` の１か所に集約し、すべてのRLSポリシーがこの関数だけを使って判定する。
判定ロジックを変更・拡張するときは、この関数の中だけを変えれば良い。

## PostgreSQL での実装

以下は、[`03_rebac-schema.sql`](./sql/03_rebac-schema.sql) の解説。

SQL ファイルは実行順が分かるように、次のように分割しています。

| ファイル | 内容 |
|---|---|
| [`01_role.sql`](./sql/01_role.sql) | 共通の `app_owner`、`app_runtime` DB ロール |
| [`02_tenant-isolation-schema.sql`](./sql/02_tenant-isolation-schema.sql) | 共通スキーマ、`tenants`、接続コンテキスト関数 |
| [`03_rebac-schema.sql`](./sql/03_rebac-schema.sql) | ReBAC のテーブル、関数、トリガー、RLS、GRANT |
| [`04_seed.sql`](./sql/04_seed.sql) | テナントとロール権限の初期データ |
| [`05_tests.sql`](./sql/05_tests.sql) | 操作ごとの動作確認シナリオ |

`01_role.sql` と `02_tenant-isolation-schema.sql` は
[テナント分離のサンプル](../tenant-isolation/README.md)で管理する定義へのシンボリックリンクです。
共通ロールの定義を重複させず、認可サンプル間で同じ内容を使用します。

### DB ロールの構成

|DBロール|用途|RLS|
|--|--|--|
| `app_owner` |テーブル・関数の所有者。マイグレーション用。ログイン不可。`SECURITY DEFINER` 関数の実行者|テーブル所湯社のため**運用されない**|
| `app_runtime` |アプリケーションから接続する DB ロール|**必ず適用される**|

`FORCE ROW LEVEL SECURITY` は設定していない。
PDP関数を `SECURITY DEFINER` （関数所有者の権限で実行）にして、所有者が `space_members` をRLSなしで参照できることを前提にしているためである。
その代わり、**アプリケーションは  `app_owner` やスーパーユーザーで接続してはならない。**

### データモデル

|テーブル|役割|
|--|--|
| `tenants` |テナント|
| `spaces` |スペース（親オブジェクト）。created_by は作成したテナント|
| `space_members`|スペースとテナントの関係（アプリケーションロール）と状態（`status`: `invited` /`active` /`left` ）|
| `role_permissions` |アプリケーションロールと権限の対応表|
| `entries` |業務データ（子オブジェクト）。`space_id` は所属するスペース、`created_by_tenant` は作成したテナントを持つ|

`role_permissions` の初期値は次の通り。対応表をテーブルで持つため「`editor` は作成不可」のような調整はデータの変更だけで済む。

|権限| `admin` |`editor` |`viewer` |
|--|--|--|--|
| `read` (参照)|✓|✓|✓|
| `create` (作成)|✓|✓||
| `update` (更新)|✓|✓||
| `manage_members` (メンバー管理)|✓|||
| `delete_orphaned` |✓（規定）|||
| `delete_any` |選択|||

作成者による削除は、アプリケーションロールに関係なく可能である。
`delete_orphaned` と `delete_any` は、作成者以外のデータを削除するための権限であり、ビジネス要件に応じてどちらか一方を `admin` に付与する

`entries` に ` tenant_id ` 列は**ない**。アクセス制御は `space_id` で行、`created_by_tenant` は削除の判定と監査に使う。

### 現在のテナントの受け渡し

アプリケーションは、トランザクションの開始時に、認証済みのテナントIDをPostgreSQLの設定パラメータ（カスタム設定）に設定する。

``` sql
BEGIN;
SET LOCAL app.tenant_id = '<テナントのuuid>';
-- ... 業務SQL ...
COMMIT;
```

`SET LOCAL` はトランザクション終了時に元にもどるため、**コネクションプールで別テナントの値が残る事故を防げる**。
`SET` (LOCALなし)は使わないこと。未設定の場合、`app.get_current_tenant_id()` は `NULL` を返し、すべてのポリシーが偽になる（なにも参照・操作できない）。

### PDP： `app.find_permitted_space_ids`

``` SQL
CREATE FUNCTION app.find_permitted_space_ids (perm TEXT) RETURNS SETOF UUID 
LANGUAGE sql STABLE SECURITY DEFINER ROWS 10
SET search_path = pg_temp, app AS $$
  SELECT sm.space_id
  FROM app.space_members AS sm
  INNER JOIN app.role_permissions AS rp ON rp.role = sm.role
  WHERE sm.tenant_id = app.get_current_tenant_id()
  AND sm.status = 'active'
  AND rp.permission = perm;
$$;
```

「現在のテナントが、指定した権限を持つスペースの集合」を返す。
将来、親子会社や委任アドの関係を追加するときも、この関数の中に判定経路を足すだけで、各テーブルのポリシーやアプリケーションのSQLは変更不要になる。

`SECURITY DEFINER` にしているのは、 `space_members` 自体にもRLSがかかっており、ポリシーの中から参照すると判定が循環するため。
関数内で必ず `app.get_current_tenant_id()` で絞っているので、他テナントの所属情報は漏れない。`SET search_path` は、`SECURITY DEFINER` 関数で推奨されている設定（search_pathの差し替えによる攻撃の防止）

### RLS ポリシー

`entries` のポリシーは次のとおり。

``` sql
CREATE POLICY entries_select ON app.entries FOR SELECT
  USING (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read'))));

CREATE POLICY entries_insert ON app.entries FOR INSERT
  WITH CHECK (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('create')))
        AND created_by_tenant = app.get_current_tenant_id ());

CREATE POLICY entries_update ON app.entries FOR UPDATE
  USING (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('update'))))
  WITH CHECK (space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('update'))));

CREATE POLICY entries_delete ON app.entries FOR delete 
  USING (
    space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read')))
    AND (
      created_by_tenant = app.get_current_tenant_id ()
      OR space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('delete_any')))
      OR (
        space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('delete_orphaned')))
        AND NOT EXISTS (
          SELECT
            1
          FROM
            app.space_members AS m
          WHERE
            m.space_id = entries.space_id
            AND m.tenant_id = entries.created_by_tenant
            AND m.status = 'active'
        )
      )
    )
  );
```

削除は、所有者であれば常に可能（スペースのメンバーである間）。作者以外は、`delete_any` 権限があれば全データを、`delete_orphaned` 権限があれば孤立データのみ削除できる（「孤立データと管理者の扱い」を参照）。

UPDATEポリシーの `WITH CHECK` の考え方は「UPDATEポリシーの `WITH CHECK` と列レベル権限」で説明する。

`space` と `space_members` にも同様にポリシーを設定している。
メンバーの追加・変更は`manage_members` 権限(admin)を持つテナントだけが行え、BがDを招待することはできない。
メンバーは物理削除せず `status = 'left'` に変更し、履歴を残す。

>[!IMPORTANT]
> **ポリシーの書き方による性能差**
>
> `space_id IN (SELECT app.find_permitted_space_ids ('read'))` と書くと、
> PostgreSQLはハッシュ化したサブプランで行を照合し、専権操作（SeqScan）になりやすい。
> `space_id = ANY (ARRAY(SELECT app.find_permitted_space_ids ('read')))` と書くと、
> 関数がInitPlanとして１回だけ評価され、**space_id のインデックスが使われる。**
>
> 20万件のデータから「更新日の新しい順に50件」を取得した実測値：
>
> | 書き方 | 実行計画 | 実行時間 |
> | --- | --- | --- |
> | `IN (SELECT ...)` | SeqScan（20万件を操作） | 約15ms |
> | `= ANY (ARRAY(SELECT ...))` | Bitmap Index Scan | 約0.35ms |
>
> データ量が増えるほど差が開くため、必ずARRAY形式でかくこと。関数の `ROWS 10` 、プランナーが使う返却行数の推定値を小さくし、インデックスを選択させやすくするための指定。

<!--  -->
> [!WARNING]
> **INSERT ... RETURNING と RLS**
>
> `INSERT ... RETURNING` では、挿入した行がSELECTポリシーも満たす必要がある。
> スペースの作成時は、作成者を `admin` として登録するトリガー（AFTER INSERT）より前にこの判定が行われるため、
> メンバーかどうかだけで判定すると RETURNING が失敗する。そのため `spaces_select` に `OR created_by = app.get_current_tenant_id ()` を加えている。

### UPDATE ポリシーの `WITH CHECK` と列レベル権限

UPDATEポリシーでは `USING` が「更新できる既存の行」を、`WITH CHECK` が「更新後の行として許される内容」を判定する。
本設定では、判定に使う列（ `space_id`、`created_by_tenant` ）の改ざんを防ぐために、次の３点を前提にしている。

**(1) WITH CHECK を省略すると、USING と同じ条件になる。** PostgreSQLの使用で、UPDATEポリシーの `WITH CHECK` を省略すると
`USING` の式が更新後の行の判定にも使われる。ただし本設計では `WITH CHECK` を明示する。

**(2) WITH CHECK は更新前後の値を比較できない。** WITH CHECK が判定するのは更新後の行だけで、「更新前から値を変えていないか」は判定できない。
そのため、ポリシーだけでは次のようになる。

 |操作|ポリシーのみの場合|
 | --- | --- |
 | Bが、更新権限を持たないスペースへデータを移す | RLS違反でエラー（WITH CHECK が効く）|
 | Bが、自分が更新権限を持つスペースへデータを移す | **成功してしまう**|
 | Bが、 `created_by_tenant` を自分に書き換える | **成功してしまう** (WITH CHECKの条件に含まれない列のため)|

このため、判断に使う列は**PostgreSQLの列レベル権限（列単位のGRANT）で、更新そのものを禁止**する。

```sql
GRANT SELECT, INSERT, DELETE ON app.entries TO app_runtime;
GRANT UPDATE (title, payload) ON app.entries TO app_runtime;
-- 更新できる列を限定
```

`space_id` や `created_by_tenant` を更新しようとすると、`permission denied` になる。
業務用の列を追加したら、このGRANTにも追加すること。
`spaces` は　`name` のみ、`space_members` は `role`、`status`、`updated_at`  のみ更新権限を付与している。

**(3) INSERTと同じ WITH CHECK は付けない。** INSERTポリシーの WITH CHECK に `created_by_tenant = 現在のテナント` を含めているが、
これをUPDATEポリシーに付けると、更新後の行の所有者がAのままであるため、**BがAの作成したデータを更新できなくなる**。
所有者と更新者が異なりうる本設計では、UPDATEの `WITH CHECK` がINSERTとは別に定める。

まとめると、行更新可否はRLS(USING と WITH CHECK)で、判断に使う列の保護は列レベル権限で、と役割を分けている。

更新者と更新日時は、トリガー関数 `app.set_updated_by_tenant()` で自動的に設定する（`updated_by_tenant`、`updated_at`）。トリガー内で値を変更する列は列レベル権限の対象外なので問題ない。

### 孤立データと管理者の扱い

**課題**：元の要件「削除は作成者のみ」のままだと、作成者がスペースと脱退した後、そのデータを削除できるテナントがいなくなる。作成者（責任者を持つ主体）がいなくなったデータを、本設計では**孤立データ（ Orphaned Data ）**と呼ぶ。
例えばadminのAが、Bにadminのアプリケーションロールを与えて（管理者の移譲）脱退すると、Aが作成したデータはBにもAにも削除できなくなる。なお、孤立データの参照・更新はスペースの権限で決まるため、残ったメンバーが引き続き行える。問題は削除だけである。

**参考：Google Drive の２つのモデル**：マイドライブはファイルごとに所有者（個人）がいる個人所有型で、所有者がいなくなる前に所有権を移す運用になる。
共有ドライブはファイルを共有ドライブ（組織）が所有するコンテナ所有型で、作成者が抜けてもファイルは残り、削除できるかはメンバーのロールで決まる。
本設計は権限の管理は共有ドライブ型だが、削除だけ作成者で決めるマイドライブ型が混ざっており、孤立データはこの混在から正日。ただし共有ドライブと違い、スペースは会社を跨ぐため、adminが別の会社でありうる点に注意が必要である。

**検討した選択肢**：作成者以外の誰が、何を削除できるかの２軸で整理した。

|| 孤立データだけ| 全データ |
|--|--|--|
| スペースの所有者（１テナント） | 所有者が孤立データを片付ける | 所有者は全データを削除できる |
| `admin`（複数可） | admin が孤立データを片付ける | admin は全データを削除できる |

**決定事項**：

1. **片付けの責任は `admin` が持つ。`admin`は何人いても良い。**
  スペースの所有者という概念は設けない。`admin` の人数や構成をビジネスごとに決められるほうが、多くの業務に合わせやすいため。
  `admin`がいなくなる問題は、下記のトリガーで防ぐ。
2. **`admin` は孤立データだけでなく、全データを削除できる。**
  `role_permissions` で adminに `delete_orphaned`（孤立データだけ、規定） か `delete_any` （全データ）のどちらかを付与する。ポリシーは両方の条件を OR でもっているため、切り替えはデータの変更だけで済む。
  `delete_any` は他テナント（他社）が作成したデータの削除を許すことになるため。採用する場合は論理削除（一定期間は復元可能にする）、監査ログ、作成者への通知を併用することを推奨する。
3. **選択の単位はシステム単位とする。**　`role_permissions` はシステム全体で１つのため。スペースごとに変えたい場合は、スペースに規定項目を持たせるか、権限の対応表をスペースごとに持つ場合がある（「未決事項」を参照）。

**孤立データの判定**：作成者が、そのスペースの有効なメンバー（`status = 'active'`）でないこと、判定はその時点のメンバーの状態で行うため、作成者がスペースに復帰すれば孤立データではなくなり、削除できるのは再び作成者だけになる。データ１件ごとに所有者の列を持たせて書き換える必要はない。

**管理者の移譲(transfer)の手順**：

1. 現在の管理者（`admin`）が後任のテナントへアプリケーションロール `admin` を付与する。
2. 現在の管理者が自分のロールを下げるか。脱退する。新しいテーブルや関数は不要。
  元の権限者が権限を持ったまま権限付きで他社にも権限を与える「委任（delegation）」とは別の操作として区別する。

**`admin` がいなくなることの防止**：トリガー関数 `app.ensure_space_has_admin()` が、`admin` の降格・脱退・削除後に有効な `admin` が0人になる変更を拒否する。

```sql
CREATE FUNCTION app.ensure_space_has_admin () RETURNS trigger 
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_temp, app AS $$
BEGIN
  PERFORM 1 FROM app.spaces WHERE id = OLD.space_id FOR UPDATE;
  IF NOT EXISTS(SELECT 1 FROM app.space_members
                WHERE space_id = OLD.space_id
                AND role = 'admin' AND status = 'active') THEN
    RAISE EXCEPTION 'スペース % の有効な admin が0人になる変更はできません', OLD.space_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;

CREATE TRIGGER space_members_ensure_admin
  AFTER UPDATE OR DELETE ON app.space_members
  FOR EACH ROW 
  WHEN (old.role = 'admin' AND old.status = 'active')
  EXECUTE FUNCTION app.ensure_space_has_admin ();
```

adminが２人いて、同時に互いを降格させると、それぞれのトランザクションでは「もう１人adminがいる」と判定されて両方とも通り、adminが0人になりうる。
これを防ぐため、数える前にスペースの行を `SELECT ... FOR UPDATE` でロックし、同じスペースへの変更を順番に処理させている。
この方法はPostgreSQLの規定のトランザクション分離レベルである `READ COMMITTED` を前提とする（`REPEATABLE READ` や `SERIALIZABLE` では、ロック待ちの後も古いスナップショットを参照するため、同じ保証は得られない）。

**残る課題**：adminは他のadminを降格・脱退させられる（最後の１人を除く）。また、管理者の移譲に受けての同意は不要となっている。どちらも「未決事項」に記載する。

### 動作確認結果

[`05_tests.sql`](./sql/05_tests.sql) を実行した結果を示す。すべて想定どおりです。

| # | 操作 | 結果 |
|---|---|---|
| 1 | Aがスペースを作成し、B=editor,C=viewerを追加、データを作成 | 成功 |
| 2 | Bが参照・更新・作成 | 成功 |
| 2 | BがAのデータを削除 | 0件（削除されない） |
| 3 | Bが `created_by_tenant` を書き変え | permission denied |
| 3 | Bが `space_id` を書き変え（別スペースへの移動） | permission denied |
| 4 | BがDをメンバーに追加 | RLS違反でエラー |
| 5 | Cが参照 | 成功 |
| 5 | Cが更新 | 0件（更新されない） |
| 5 | Cが作成 | RLS違反でエラー |
| 6 | Dがデータ・スペース・メンバーを参照| 全て0件 |
| 7 | テナント未設定で参照 | 0件 |
| 8 | Aが参照 | Bによる更新（ `updated_by_tenant` = B` ）とBが作成したデータが見える|
| 8 | AがBの作成したデータを削除 | 0件（削除されない） |
| 8 | Aが自分のデータを削除 | 1件削除 |
| 9 | AがCの状態を `left` に変更したあと、Cが参照 | 0件 |
| 10 | 唯一のadminであるAが脱退 | エラー（adminが0人になる変更はできない） |
| 12 | AがBをadminにしてから脱退（管理者の移譲） | 成功 |
| 13 | C(editor)がAの孤立データを削除 | 0件（削除されない） |
| 13 | B(admin)が在籍中のCが作成したデータを削除 | 0件（孤立データではない） |
| 13 | B(admin)がAが作成したデータを削除 | 1件削除 |

実行手順：

```sh
./run-tests.sh
```

接続先のホストやユーザーは、`PGHOST` と `PGUSER` で変更できます。
スクリプトは既存の `demo_authz_rebac` を削除してから再作成します。

`01_role.sql` と `02_tenant-isolation-schema.sql` はテナント分離のファイルへのシンボリックリンクです。
`05_tests.sql` は確認後に `entries`、`space_members`、`spaces` のテストデータを削除し、
`04_seed.sql` の初期データを残します。

### 拡張の方向性

いずれもPDP関数 `app.find_permitted_space_ids()` に判定経路を追加する形で実装する。

**スペース内でのデータ分類による制御**：同じスペース内でも一部のデータだけCに見せたい場合は、まずスペースを分けることを検討する。
それが業務上不自然なら。 `entries` にデータ分類（例：通常/秘密）の属性を持たせ、メンバーごとに参照できる分類を設定する。
これはABAC（属性ベースのアクセス制御）の要素を加えることにあたる。分類の種類は少数に限定し、オブジェクト単位のACLに戻らないようにする。

**テナントの親子関係（子会社など）**：「B'はBの子会社で、Bと同じ権限を持つ」場合は、テナント間の親子関係のテーブルを作り、 `find_permitted_space_ids()` で親テナントの所属もたどる。

``` sql
CREATE TABLE app.tenant_relations (child_tenant uuid, parent_tenant uuid);
```

**権限の委任**：「BがCに期限付きで編集権限を委任する」場合は、委任のテーブルを作り、有効期限内のものを `app.find_permitted_space_ids()` の結果に含める。

``` sql
CREATE TABLE app.delegations (
  space_id uuid, from_tenant uuid, to_tenant uuid, role text, expires_at timestamptz  
);
```

`find_permitted_space_ids()` を拡張した場合のイメージ：

``` sql
  SELECT space_id FROM app.space_members WHERE tenant_id = :me      -- 直接の所属
  UNION 
  SELECT m.space_id FROM app.space_members m 
    INNER JOIN tenant_relations r ON r.parent_tenant = m.tenant_id
    WHERE r.child_tenant = :me                                      -- 親テナント経由
  UNION   
  SELECT space_id FROM app.delegations 
  WHERE to_tenant = :me AND expires_at > now();                     -- 委任
  --（実際には書く経路でアプリケーションロールから権限への絞り込みも行う）
```

**スペースの階層化*： スペースに親スペースを持たせ、親スペースのメンバーはこスペースも参照できるようにする。
階層が深くなり再起的な判定が増える場合には、「参考：外部の認可サービスによるReBAC」の利用を検討する目安になる。

### 運用・実装上の注意点

**サイドチャンネルによる存在の推測**：RLSで行を隠しても、一位瀬谷区違反（「その値はすでに存在する」）、外部キー制約の成否mAPIの `403` と`404` の使い分け、件数や集計値から、データの存在を推測されうる。
主キーにはUUIDを使い、一位制約違反はスペース単位で設定し、APIでは権限がない場合と存在しない場合を同じレスポンス（ `404` ｀）にする。

**接続するDBロール**：アプリケーションは必ず `app_runtime` ロールで接続する。
管理画面やバッチ処理で `app_owner` を使う場合には、RLSが適用されないことを前提に設計する。

**インデックス**： `entries(space_id, ...)` は必須。よく使う並び順の列（更新日時など）を後ろにつけた複合インデックスにする。
`space_members(tenant_id, status)` も `find_permitted_space_ids()` での検索に使うため必須。

**監査ログ**：複数のテナントが同じデータを更新するため、updated_by_tenant に加えて変更履歴（誰が・いつ・なにを変更したか）を記録するテーブルを早めに用意する。

**列単位の更新制御**：「Bは一部の列だけ更新できる」といった要件はRLSでも列レベル権限（DBロール単位）でも表現できない。トリガーまたはアプリケーション側で検証する。

**adminの不在**：トリガーで防いでいる（「孤立データと管理者の扱い」を参照）。トランザクション分離レベルを READ COMMITTED 以外に変える場合には、防ぎ方を見直すこと。

## 用語と出典

| 用語 | 意味 |　位置付け |
|---|---|---|
|アクセス制御|誰がどの資源にどの操作を行えるかを決め、強制する仕組み。判定することを「認可」と呼ぶ。|一般用語|
|ACL(Access Control List)|対象ごとに、誰がどの操作を行えるかを列挙するアクセス制御方式。|一般用語|
|RBAC(Role-Based Access Control)|ユーザーに直接権限を割り当てるのではなく、ロールに権限を割り当て、ユーザーにロールを割り当てるアクセス制御方式。ロール間の継承は「海藻型RBAC」として定義される|NISTのモデルをもとに ANSI INCITS 359として標準化|
|スコープ付きのロール割り当て|ロールの割り当てを特定のリソース範囲に限定する方式（例：Azure RBACのスコープ）| 業務上の呼び方。規格の用語ではない|
|ABAC(Attribute-Based Access Control)|主体・対象・環境の属性の組み合わせで判定する方式。|NIST SP 800-162 で定義 |
|ReBAC(Relationship-Based Access Control)|主体と対象、または対象同士の関係から権限を導く方式。ロールも関係の一種として表現できるため、RBACを包含できる|学術的に定式化（Fongら2011年）。GoogleのZanzibar論文（2019年）以降、産業界で普及|
|親オブジェクトによる権限継承|親（コンテナ）に付与した権限を子オブジェクトに引き継ぐこと|ReBACの典型的なパターン|
|PDP(Policy Decision Point)|アクセス要求に対して、ポリシーに基づき許可・拒否を判定する機能。|XACML（OASIS標準）などで使われる用語|
|RLS(Row-Level Security)|行単位でアクセスを制御するデータベースの機能。PostgreSQLでは「行セキュリティポリシー」|PostgreSQLの機能|
|列レベル権限|列単位で付与する権限(GRANT UPDATE (列名) ON テーブル名 TO ロール名)|PostgreSQLの機能|
|マテリアライズ| 計算結果を事前に保存しておくこと（マテリアライズどビューと同じ意味）|一般用語|
|new enemy problem|権限を取り消した直後に、古い権限情報で判定されてアクセスを許してしまう問題|Zanzibar論文（2019年）の用語。定訳なし|
|スペース|データをまとめて管理する単位。スペースのメンバーに対して、スペース内のデータへのアクセス権限を付与する。|本書での呼び方|
|作成者|データを作成したテナント。( `created_by_tenant` )。削除の判定と監査に使う。変更しない|本書での呼び方|
|孤立データ（orphaned data）|作成者など責任を持つ主体がいなくなったデータ。本資料では、作成者がスペースの有効なメンバー出ないデータ|一般用語|
|移譲(transfer)|権限を他社に移し、元の権限者は失うこと。本資料では管理者の移譲|一般用語|
|委任(delegation)|権限の一部を他者に与えること。元の権限者は権限を保持する|一般用語|

## 参考：外部の認可サービスによる ReBAC

現時点では不要と判断したが、しょうりゃいの選択肢として要点のみ記す。

**Zanzibar**：Googleが社内で使用している認可シシテム。2019年に論文で設計が公開された。製品やライブラリとしては提供されておらず、規格でもない。
権限を `document:123#viewer@user：alice` のような「オブジェクト・関係・主体」のくみ（relation tuple, 関係タプル）で表現する。

**実装**：Zanzibarの論文をもとにしたOSSや製品として、SpiceDB, OpenFGA, Ory Keto, Permify などがある。いずれも独立した認可サービス（PDP）として動作し、アプリケーションからAPIやSDKで問い合わせる、スキーマの記述言語やAPIは製品ごとに異なる互換性はない。

**本設計との対応**：tenant・space・entry はReBACでいう「オブジェクトの型」、admin・editor・viewer は「関係」、スペースからデータへの権限継承は「親オブジェクトによる権限継承」にあたる。本設計はReBACの基本形をPostgreSQL内で実装したものと位置付けられる。

**導入する場合の構成**：「どのテナントがどのスペースにどの権限を持つか」の判定だけを認可サービスに移し、データ本体と行の絞り込みはPostgreSQLに残す。
認可サービスで扱い単位はスペースまでとし、データ１件ごとの関係は持たせない。PDP関数 `find_permitted_space_ids()` の中身を、認可サービスの判定結果を参照する形に差し替えれば、RLSポリシーやアプリケーションのSQLは変更せずに移行できる。

**性能と可溶性**：リクエストごとに認可サービスへ一覧の問い合わせを行うと、ネットワークの往復と列挙処理による遅延（数十〜数百ms）が加わり、認可サービスの障害時にはシステム全体が停止する。
導入する場合には、認可サービスの判定結果をPostgreSQLのテーブルにマテリアライズし、RLSはそのテーブルを参照する構成にする。権限を取り消す変更だけは即時に反映させる（new enemy problem への対策）。

**導入を検討する目安**：テナントの親子関係、権限の委任、スペースの階層化が重なり、`find_permitted_space_ids()` の再起的な判定やUNIONの保守が困難になったとき。

## 未決事項

|項目|内容|
|---|---|
|メンバーでなくなった後の削除|所有者がスペースのメンバーでなくなった後も、自分のデータを削除できるべきか（現状・不可、孤立データとしてadminが片付ける）|
|脱退したテナントのデータ|メンバーでなくなったテナントが作成したデータを、スペースに残すか引き受けるか|
|メンバー追加の承認| adminが単独で追加できる現状でよいか、既存メンバーの承認を必要とするか('status' = 'invited' を利用)|
|削除範囲の選択単位|`delete_orphaned` と `delete_any` をシステム単位で選ぶか、スペースごとに選べるようにするか|
|admin同士の降格|adminが他のadminを降格・脱退させられる現状でよいか|
|管理者移譲の同意|新しい管理者となるテナントの同意を必要とするか|
|脱退した作成者からのスペースの参照|space_selectの「作成社は参照できる」条件により、脱退後もスペースの行（名前）が見える。データは見えない。完全に見えなくするなら、スペースの作成を関数経由にしてこの条件をはずす|
|スペースの粒度| なにを１つのスペースとするか（取引先のくみ後と／案件ごと／契約ごと）|
|データ分類の要否|スペース内でデータ分類による制御が必要になるか|
|物理削除か論理削除か| `entries` の削除を論理削除にsるか（監査要件による）|
|変更履歴|監査ログのテーブル設計|
