# テナント分離とテナント内RBAC

PostgreSQLの行レベルセキュリティ（RLS）によるテナント分離に、
ロールベースアクセス制御（RBAC）を組み合わせる方法を検討します。
このREADMEとSQLは整理中であり、SQL例は旧版から移したものです。

## 背景と要件

複数のテナントが1つのデータベースを利用し、各テナントには複数のユーザーが所属します。
各ユーザーはテナント内に割り当てられたロールに応じて操作できますが、
他テナントのデータは参照・変更できません。

共通のDBロールとコネクションプールを使い、リクエストごとにテナントIDとユーザーIDを渡します。
ユーザーごとのDBロールは作成しません。この例ではテナント間共有、所有者による例外、
ReBAC、ユーザー認証およびパスワード管理は扱いません。

テナント分離の基本的な考え方は[テナント分離の検討](../tenant-isolation/README.md)にも記載しています。

## 検討した方式と設計の考え方

### テナント境界と操作権限

テナント境界はすべての操作に共通する必須条件であり、操作権限はユーザーや操作によって異なります。
同じPERMISSIVEポリシーに別々に記述するとORで結合され、境界が緩む可能性があります。
そこで旧SQL例では、テナント境界をRESTRICTIVE、操作権限をPERMISSIVEとして分離しています。

PostgreSQLでは、少なくとも1つのPERMISSIVE条件と、すべてのRESTRICTIVE条件を満たす必要があります。
テナント分離だけの例から発展させる場合、テナント内のすべての操作を許可する
PERMISSIVEポリシーは取り除く必要があります。残すと新しいRBAC条件とORで結合されるためです。

### ロールと権限

ロール名をポリシーに直接書く代わりに、ロールと権限を別々に管理し、権限名で操作を判定します。
ロールに含める権限の変更は対応表の変更で表現でき、RLSポリシーは操作に必要な権限を表します。

| テーブル | 役割 | 範囲 |
|---|---|---|
| `roles` | ロール定義 | 共通 |
| `permissions` | 権限定義 | 共通 |
| `role_permissions` | ロールと権限の対応 | 共通 |
| `users` | ユーザー | テナントごと |
| `user_roles` | ユーザーへのロール割り当て | テナントごと |
| `documents` | 認可確認用のデータ | テナントごと |

旧SQL例では複数ロールの権限をORで合算し、拒否権限は設けません。
初期データは次のロールを持ちます。

| ロール | ドキュメント権限 |
|---|---|
| Reader | `document.read` |
| Editor | `document.read`、`document.create`、`document.update` |
| Administrator | 全権限 |

`user.role.read`は同一テナントのロール割り当ての参照を許可し、
`user.role.assign`は他ユーザーへのロール追加・解除を許可します。
`user.role.read`がなくてもユーザーは自分のロール割り当てを参照できます。
自分自身の割り当ては変更できません。UPDATEを許可せず、INSERTとDELETEで追加・解除を表現します。
管理者が他のユーザーにAdministratorを付与することは可能です。
`users`の行の参照には、自分の行であっても`user.read`が必要です。

DBロールに付与するSQL権限とRLSの行単位の条件は別々に適用されます。
runtimeには`users`のSELECT、`user_roles`のSELECT・INSERT・DELETE、
`documents`のSELECT・INSERT・UPDATE・DELETE、共通マスタのSELECTを付与し、
`tenants`への権限は付与しない構成です。

### 権限判定とRLSの再帰

`user_roles`のポリシーから権限判定関数を呼び、その関数が同じテーブルを読む場合、
呼び出し元の権限で評価するとポリシーが再帰する可能性があります。
旧SQL例では`app.has_permission()`を`SECURITY DEFINER`にし、テーブル所有者の権限で
ロール割り当てを参照します。`user_roles`ではRLSを有効にしますが、FORCEは設定しません。

この挙動は関数所有者がテーブル所有者であることと、FORCEが無効であることに依存します。
`SECURITY DEFINER`自体がRLSを自動的に迂回するわけではありません。旧SQL例では
`search_path`の固定、テーブルのスキーマ修飾、PUBLICからのEXECUTE剥奪を行います。
所有者権限が強い点を踏まえ、判定専用のNOLOGINロールを使う構成も検討対象です。
呼び出し元の権限で実行する`SECURITY INVOKER`を使い、関数から見える行や
ポリシーを工夫して再帰を避ける方法も比較対象になります。

### テナントとユーザーのコンテキスト

旧SQL例では、各トランザクション内で`app.tenant_id`と`app.user_id`を`SET LOCAL`で設定します。
両方を権限判定の条件に使い、一致するロール割り当てがなければ権限なしと判定します。
`user_roles`の複合外部キーは、割り当てが同一テナントのユーザーを参照することを保証します。

`SET LOCAL`はトランザクション終了時に設定前の値に戻り、プール接続の利用時に役立ちます。
ただし値の真正性は保証しません。共通DBロールで任意SQLを実行できる場合、別のテナントや
ユーザーを設定できるため、アプリケーションを信頼する前提です。
通常の`SET`でセッションに残っていた値は`SET LOCAL`終了後に復元される点にも注意します。
トランザクション単位のプーリングでは関連するSQLを同じトランザクション内に収める必要があり、
文単位のプーリングはこの複数文のトランザクション方式には適しません。
より強い検証方法として署名されたコンテキストや検証済みJWTの利用も検討できますが、
このSQL例には実装されていません。

### 所有者による例外

テナント内で、ロールによる許可とは別に「作成者も参照できる」とする方式も考えられます。
その場合もテナント境界は必須条件とし、権限による許可と所有関係による許可を区別して検討します。
この例のSQLでは所有者による例外は設けていません。

### 複合キーと制約

旧SQL例では、テナント固有データの主キーや外部キーに`tenant_id`を含めます。
異なるテナントで同じローカルIDを使用でき、参照整合性をテナント境界に沿わせられます。
RLSはUNIQUE制約や外部キー制約の検査を隠さないため、エラーからデータの存在を推測される可能性も考慮します。
複合キーはその一部を減らしますが、エラーや処理時間などのサイドチャネルをすべて防ぐものではありません。

## SQL例

2つの既存SQL例を残しています。いずれも整理・検証中で、同じDBロール名やスキーマを使用するため、
混ぜて実行せず、それぞれ独立した検証環境で扱います。

### 段階的に設定する例

[sql](./sql/)は、テナント分離を先に設定し、その後RBACポリシーを追加する構成です。

| 順序 | SQL | 内容 |
|---|---|---|
| 1〜5 | `01_roles_and_schema.sql`〜`05_tenant_seed.sql` | ロール、テナント分離、テストデータ |
| 6〜9 | `06_rbac_tables.sql`〜`09_rbac_seed.sql` | RBACのテーブル、権限、ポリシー、テストデータ |
| 確認 | `10_tenant_tests.sql`、`11_rbac_tests.sql` | テナント分離とRBACのテスト例 |
| 性能 | `12_performance.sql` | 権限判定と実行計画の確認例 |

`10_tenant_tests.sql`は`01`〜`05`の後、`06`〜`09`を適用する前に実行します。
`11_rbac_tests.sql`と`12_performance.sql`は`09`までの適用後に実行します。

### テナント分離とRBACをまとめて設定する例

[sql/combined](./sql/combined/)は、テナント分離とRBACをまとめて設定する別の構成です。
`01_roles_and_schema.sql`から`05_seed.sql`まで番号順にセットアップし、
`06_runtime_tests.sql`で操作を、`07_performance.sql`で実行計画を確認します。
性能確認では`EXISTS`と`COUNT(*) > 0`の比較例も含みます。

両方のSQL例では、`app_owner`はNOLOGINの所有者、`app_runtime`はアプリケーション用のLOGINロールです。
パスワードはSQLに含まないため、必要な場合は管理者接続で`\password app_runtime`などを使って設定します。
セットアップやシードは管理者権限で行い、テストはruntimeの権限で実行します。

初回構築用のSQLであり、再実行可能なマイグレーションではありません。
ロールはクラスタ全体で共有され、既存ロールの設定はスクリプトが期待する属性と異なる可能性があります。
他の例と同じDBや既存環境に重ねず、内容を確認したうえで専用の検証環境で実行してください。
エラーを意図するテストはブロックごとに実行します。

## 確認したい動作

次はSQL例に基づく期待結果と追加の確認観点であり、この整理時点での新たな実行結果ではありません。
すべての観点が既存テストSQLに含まれているわけではありません。

### テストデータとドキュメント操作

両例ではTenant AのAlice（Administrator）、Bob（Reader）、Carol（ReaderとEditor）、
Tenant BのDave（Administrator）を使います。各ユーザーの操作は自分のテナントに限られます。

| 操作 | Alice | Bob | Carol | Dave |
|---|---|---|---|---|
| SELECT | 許可 | 許可 | 許可 | 許可 |
| INSERT | 許可 | 拒否 | 許可 | 許可 |
| UPDATE | 許可 | 拒否 | 許可 | 許可 |
| DELETE | 許可 | 拒否 | 拒否 | 許可 |

### テナント境界と制約

| 操作 | 期待結果 |
|---|---|
| 他テナントの行をSELECT、UPDATE、DELETE | 見えない、または対象0件 |
| 他テナントの行のINSERT、テナントIDを変更するUPDATE | RLS違反 |
| 別テナントにしか存在しないユーザーを作成者に指定 | 複合外部キー違反 |
| 異なるテナントで同じローカルIDやユーザー名を使用 | 登録可能 |
| 同じテナントでユーザー名を重複 | UNIQUE違反 |
| 別テナントのロール割り当てを参照・変更 | 許可されない |

### ロール割り当て

| 操作 | 期待結果 |
|---|---|
| AliceがBobにEditorやAdministratorを付与、またはEditorを解除 | 許可 |
| Aliceが自分にロールを追加・解除 | INSERTはRLS違反、DELETEは0件 |
| Bobが他のユーザーのロールを追加・解除 | INSERTはRLS違反、DELETEは0件 |
| Bobがロール割り当てを参照 | 自分の割り当てだけが見える |
| AliceがTenant Aのロール割り当てを参照 | Tenant Aの割り当てが見える |

### コンテキストと権限判定

| 操作 | 期待結果 |
|---|---|
| テナントID未設定 | テナントの行を取得できない |
| ユーザーID未設定、またはロール割り当てのない組み合わせ | 権限判定はfalse |
| 不正なUUIDを設定 | UUID変換エラー |
| COMMIT / ROLLBACK後のコンテキスト | `SET LOCAL`前の状態に戻る |
| 明示的なトランザクション外で`SET LOCAL` | 後続のSQL文には設定が残らない |
| 同じ接続を別ユーザーで再利用 | 前のリクエストのコンテキストを引き継がない |
| 未定義の権限名を判定 | false |
| RLSから権限判定を呼び出す | 再帰エラーなし |
| runtimeから許可のない`users`の更新や、所有権・関数定義の変更 | SQL権限エラー |

成功・対象0件・エラーを区別し、エラーのSQLSTATEも確認します。実際のUPDATEや`RETURNING`に
必要なSELECTポリシーはSQLの形によって異なります。DBの詳細エラーはそのまま外部APIに返さないでください。

性能はデータ量や実行計画に依存します。`EXISTS`は存在確認を表現しますが、常に最速とは限りません。
別の方式として、権限のあるテナントIDの集合を返して`IN`で照合する方法や、JOINによる判定も比較対象です。
関数が必ず1回だけ評価されると仮定せず、インデックスやInitPlanの有無を
`EXPLAIN (ANALYZE, BUFFERS)`で確認します。`EXPLAIN ANALYZE`はSQLを実行するため、
更新系の確認はトランザクション内で行い、必要に応じてROLLBACKします。
特に`user_roles(tenant_id, user_id, role_id)`、`role_permissions(role_id, permission_id)`、
`permissions(name)`の利用状況や、逆引きインデックスの必要性を実際の負荷で比較します。

## 未決事項

- テナントとユーザーの所属をDB側でも事前に検証するか。
- 権限判定関数の所有者をテーブル所有者から分離するか。
- 所有者の構成を変更し、`user_roles`にもFORCE RLSを適用できるか。
- `user.read`を持たないユーザーに自分の`users`行の参照を許可するか。
- ユーザーや共通ロール・権限マスタを管理する経路をどう設計するか。
- `documents.updated_at`をトリガーで更新するか。
- 実際に使用するUPDATEや`RETURNING`で必要なSELECT権限・ポリシーは何か。
- 実際のアクセスパターンに必要なインデックスと、権限判定の方式をどう選ぶか。
- SQLの自動テスト方法と対象とするPostgreSQLのバージョンをどう定めるか。

## テナント分離とRBACをまとめて設定する例の検討記録

以下は整理前の検討記録です。テスト表は期待結果であり、すべてが実行済みという意味ではありません。
SQLファイルは`sql/combined/`にあります。テスト表のT-02は、同じIDがテナントAにも存在する場合、
IDだけで検索するとAの行が返るため、BのテナントIDも指定して確認する必要があります。

### マルチテナント分離とテナント内RBAC

#### このサンプルについて

複数テナントが同じ PostgreSQL データベースを利用する構成で、次の2階層のアクセス制御を実装・検証します。

1. **テナント分離**: `tenant_id` によって、他テナントのデータを参照・変更できないようにする
2. **テナント内RBAC**: ユーザーに割り当てられたロールと権限によって、テナント内で実行できる操作を制御する

このサンプルでは、テナント間のデータ共有、所有者間の関係に基づくReBAC、ABAC、ユーザー認証そのもの、パスワード管理は扱いません。

アプリケーションは共通の `app_runtime` ロールで接続し、トランザクションごとに `app.tenant_id` と `app.user_id` を設定します。ユーザーごとの PostgreSQL ロールは作成しません。

#### 設計の全体像

##### アクセス制御の2階層

テナント境界とユーザー権限は別の責務として扱います。

- `tenant_id`: どのテナントの行を扱えるか
- `user_id`: そのテナント内で何の操作を許可されているか

テナント境界はRLSのRESTRICTIVEポリシーで強制し、操作権限はPERMISSIVEポリシーで表現します。これにより、権限ポリシーを追加してもテナント境界をOR条件で迂回しない構成にします。

##### ロールと権限

ロールは全テナント共通のマスタです。ユーザーへのロール割り当てはテナント固有データとして `user_roles` に保存します。

- 1ユーザーに複数ロールを割り当て可能
- 複数ロールの権限はOR（許可権限の合算）
- Deny権限は設けない
- 一般ユーザーは自分のロール割り当てを参照できる
- `user.role.read` を持つユーザーは同一テナント内の全ユーザーの割り当てを参照できる
- `user.role.assign` を持つユーザーは、自分以外のユーザーにロールを追加・解除できる
- 自分自身のロール割り当ては変更できない

初期ロールは次のとおりです。

| ロール | 権限 |
|---|---|
| Reader | `document.read` |
| Editor | `document.read`, `document.create`, `document.update` |
| Administrator | 全権限 |

権限名の一覧は `sql/combined/05_seed.sql` を参照してください。

#### 検討した項目と設計判断

ここでは、実装結果だけでなく、設計時に検討した問題と判断を記録します。別のシステムにそのまま適用できる一般解ではなく、このサンプルの前提に基づく判断です。

##### 1. テナント分離とRBACを分ける

**問題**: テナント内の操作権限と、他テナントへのアクセス禁止を同じ条件にまとめると、権限追加時にテナント境界を誤って緩める可能性があります。

**考え方**: テナント境界はすべての操作に共通する必須条件、RBACは操作ごとに異なる許可条件です。

**判断**: `tenant_id` による境界をRESTRICTIVEポリシー、RBACをPERMISSIVEポリシーとして分離します。PostgreSQLではPERMISSIVEポリシー同士はOR、RESTRICTIVEポリシーはANDとして評価されます。したがって、テナント条件を別のPERMISSIVEポリシーにしてはいけません。

##### 2. 複合主キーと制約による情報漏洩

**問題**: RLSで行を隠しても、UNIQUE制約や外部キー制約の検査はRLSの行可視性とは独立して動作します。単独のIDをグローバル一意にした場合、制約違反の違いから他テナントの値の存在を推測される余地があります。

**選択肢**: グローバル一意IDを維持する方法と、テナントIDを含む複合キーにする方法があります。

**判断**: このサンプルでは `users` と `documents` の主キーを `(tenant_id, id)` とします。テナント固有データへの外部キーにも `tenant_id` を含めます。これにより、別テナントで同じUUIDを使用でき、参照整合性もテナント境界に沿います。

**注意点**: 複合キーは制約由来の推測可能性を減らすもので、エラー内容・処理時間などのサイドチャネルを完全に解消するものではありません。DBエラーの詳細をそのまま外部APIに返さないことも必要です。

##### 3. PERMISSIVEとRESTRICTIVEの使い分け

**問題**: PostgreSQLの複数ポリシーは単純にすべてANDで結合されるわけではありません。

**整理方法**:

- PERMISSIVE: どれか1つを満たせば許可（OR）
- RESTRICTIVE: すべてを満たす必要がある（AND）
- 実効条件: 少なくとも1つのPERMISSIVE条件を満たし、かつすべてのRESTRICTIVE条件を満たす

**判断**: テナント分離をRESTRICTIVE、SELECT/INSERT/UPDATE/DELETEのRBACをPERMISSIVEにします。操作ごとの許可条件を追加しても、テナント境界は必ず残ります。

##### 4. `SECURITY DEFINER` とRLS再帰

**問題**: `user_roles` のSELECTポリシーが権限判定関数を呼び、その権限判定関数が `user_roles` を読むと、通常の呼び出し権限ではRLSポリシーが再評価され、再帰的なポリシー評価になる可能性があります。

**選択肢**:

- SECURITY INVOKERのまま、関数から見える行とポリシー構造を工夫する
- SECURITY DEFINERで、関数所有者の権限により権限判定を実行する

**判断**: 初期サンプルでは `app.has_permission()` をSECURITY DEFINERにします。関数所有者はNOLOGINの `app_owner` とし、`search_path` を固定し、関数内でスキーマ修飾します。PUBLICからのEXECUTEも剥奪します。

この方式では、`user_roles` はRLSをENABLEにしますがFORCEは設定しません。テーブル所有者である `app_owner` がSECURITY DEFINER関数内で参照するときにRLSを迂回できるようにするためです。
通常接続の `app_runtime` は所有者ではなく、BYPASSRLSも持たないため、直接RLSを迂回できません。

**注意点**: `app_owner` はテーブル所有者なので強い権限を持ちます。より厳密な分離が必要なら、権限判定専用のNOLOGINロールに関数所有権を分ける設計も比較対象になります。SECURITY DEFINERを使うだけで自動的に安全になるわけではありません。

##### 5. `SET LOCAL` とコネクションプール

**問題**: プールされた接続でセッション変数を通常の `SET` にすると、前のリクエストの値が次のリクエストに残る危険があります。

**判断**: 各トランザクションの開始後に `SET LOCAL app.tenant_id` と `SET LOCAL app.user_id` を設定し、DB操作を同じトランザクション内で完結させます。COMMIT/ROLLBACKで値は元に戻ります。

**注意点**: `SET LOCAL` は値の有効期間を制御するだけで、設定値の真正性を保証しません。`app_runtime` が任意のGUCを設定できるため、アプリケーションサーバーを信頼境界とする設計です。SQLインジェクションなどで任意SQLを実行されると、別ユーザー・別テナントへのなりすましが可能です。RLSだけでこの問題を解決することはできません。

##### 6. `EXISTS` による権限判定

**問題**: 権限の有無を確認する処理で、JOINして件数を数えるか、存在確認を行うかを検討しました。

**判断**: `app.has_permission()` は `EXISTS` を使います。存在確認という目的に直接対応し、条件に一致する行が見つかれば探索を終了できる可能性があります。

**注意点**: `EXISTS` が常に高速とは限りません。データ量、統計情報、インデックス、実行計画によって変わるため、`EXPLAIN (ANALYZE, BUFFERS)` で確認します。SECURITY DEFINER関数の呼び出し回数やInitPlan化の有無も確認対象です。

##### 7. ロール割り当てをINSERT/DELETEに限定

**問題**: ロール割り当てをUPDATE可能にすると、割り当て先ユーザーやロールを変更する操作まで考慮する必要があります。また、自分自身の権限を変更できると自己権限昇格につながります。

**判断**: 割り当ての追加はINSERT、解除はDELETEで表現し、UPDATE権限・ポリシーは設けません。`user.role.assign` を持つユーザーでも、自分自身の割り当ては変更できません。管理者が他ユーザーにAdministratorを付与することは許可します。

##### 8. DB権限とRLSの役割

**考え方**: GRANT/REVOKEはテーブル・操作単位の権限、RLSは行単位のアクセス制御です。RLSポリシーが許可していても、SQL権限がなければ操作できません。逆に、GRANTがあってもRLS条件を満たさなければ対象行を操作できません。

**判断**: `app_runtime` には必要最小限のテーブル権限を付与します。`users` はSELECTのみ、`user_roles` はSELECT/INSERT/DELETE、`documents` はSELECT/INSERT/UPDATE/DELETE、共通マスタはSELECTのみです。

##### 9. ユーザーとテナントの整合性

`tenant_id` と `user_id` は別々のGUCとして保持します。`user_roles` の複合外部キーでユーザーとテナントの整合性を保証し、権限判定時にも両方の値を条件に使います。初期サンプルでは、両GUCの組み合わせを別関数で事前検証する仕組みまでは追加しません。GUCを正しく設定する責任はアプリケーション側にあります。

#### テーブル構成

| テーブル | 用途 | テナント固有 |
|---|---|---|
| `tenants` | テナント | いいえ |
| `users` | ユーザー | はい |
| `roles` | ロールマスタ | いいえ |
| `permissions` | 権限マスタ | いいえ |
| `role_permissions` | ロールと権限の対応 | いいえ |
| `user_roles` | ユーザーへのロール割り当て | はい |
| `documents` | RLS/RBAC検証用データ | はい |

テナント固有テーブルの主キー・外部キーには、必要に応じて `tenant_id` を含めます。

#### DBロールと関数

- `app_owner`: NOLOGIN。スキーマ・テーブル所有者および権限判定関数所有者
- `app_runtime`: アプリケーション接続用。LOGIN、NOBYPASSRLS、テーブル所有者ではない

`app.current_tenant_id()` と `app.current_user_id()` はトランザクションのGUCをUUIDとして読み取ります。
未設定の場合はNULLを返します。`app.has_permission(text)` は現在のテナント・ユーザーに割り当てられたロールをたどり、権限の存在を判定します。

#### セットアップ

対象は PostgreSQL 13 以降です（`gen_random_uuid()` を利用）。本サンプルは初回構築用です。ロール・スキーマ・テーブルが既に存在するDBへの再実行用マイグレーションではありません。

以下は管理者権限を持つセットアップ接続で実行します。

1. `sql/combined/01_roles_and_schema.sql`
2. `sql/combined/02_tables.sql`
3. `sql/combined/03_privileges.sql`
4. `sql/combined/04_functions_and_policies.sql`
5. `sql/combined/05_seed.sql`

`app_runtime` のパスワードはSQLファイルに記載せず、管理者接続から `\password app_runtime` などで設定してください。`app_owner` はNOLOGINです。

#### テストと期待結果

##### テストデータ

`sql/combined/05_seed.sql` は次のデータを作成します。

| テナント | ユーザー | ロール |
|---|---|---|
| Tenant A | Alice | Administrator |
| Tenant A | Bob | Reader |
| Tenant A | Carol | Reader + Editor |
| Tenant B | Dave | Administrator |

Tenant AにはAlice/Bobが作成したドキュメント、Tenant BにはDaveが作成したドキュメントを用意します。テナントをまたいで同じUUIDを使えることを確認できるよう、サンプルIDは固定値です。

##### 期待する操作権限

| 操作 | Alice (Admin) | Bob (Reader) | Carol (Reader+Editor) | Dave (Admin) |
|---|---:|---:|---:|---:|
| SELECT | 許可 | 許可 | 許可 | 許可 |
| INSERT | 許可 | 拒否 | 許可 | 許可 |
| UPDATE | 許可 | 拒否 | 許可 | 許可 |
| DELETE | 許可 | 拒否 | 拒否 | 許可 |

Daveの結果はTenant B内に限ります。Alice/Bob/CarolはTenant A内に限ります。

##### テナント分離テスト

| テスト | 操作 | 期待結果 |
|---|---|---|
| T-01 | Tenant AでTenant AのdocumentsをSELECT | Tenant Aの行だけ取得 |
| T-02 | Tenant AでTenant BのIDを指定してSELECT | 0件 |
| T-03 | Tenant AでTenant BのIDを指定してUPDATE | 0件 |
| T-04 | Tenant AでTenant BのIDを指定してDELETE | 0件 |
| T-05 | Tenant AのGUCでTenant Bのtenant_idを指定してINSERT | RLS違反 |
| T-06 | UPDATEでtenant_idをTenant Bに変更 | RLS違反 |
| T-07 | Tenant Aのdocumentのcreated_byにTenant Bのuser_idを指定 | 複合FK違反 |
| T-08 | Tenant AとTenant Bで同じローカルUUIDを使用 | 両方登録可能 |
| T-09 | Tenant AからTenant Bのuser_rolesを参照 | 0件 |

##### RBACテスト

| テスト | 操作 | 期待結果 |
|---|---|---|
| R-01 | ReaderがSELECT | 許可 |
| R-02 | ReaderがINSERT | 拒否（RLS違反） |
| R-03 | ReaderがUPDATE | 対象行が不可視となり0件、またはSELECT権限等の条件に応じた拒否 |
| R-04 | ReaderがDELETE | 対象行が不可視となり0件 |
| R-05 | EditorがSELECT/INSERT/UPDATE | 許可 |
| R-06 | EditorがDELETE | 拒否 |
| R-07 | Administratorが全操作 | 許可 |
| R-08 | Reader + EditorでINSERT/UPDATE | 許可 |
| R-09 | Reader + EditorでDELETE | 拒否 |

##### ロール割り当てテスト

| テスト | 操作 | 期待結果 |
|---|---|---|
| A-01 | AliceがBobにEditorを付与 | 許可 |
| A-02 | AliceがBobからEditorを解除 | 許可 |
| A-03 | AliceがBobにAdministratorを付与 | 許可 |
| A-04 | Aliceが自分にロールを追加 | RLS違反 |
| A-05 | Aliceが自分のロールを解除 | 0件 |
| A-06 | Bobが他ユーザーのロールを変更 | INSERTはRLS違反、DELETEは0件 |
| A-07 | Bobが自分のロール割り当てを参照 | 自分の割り当てを取得 |
| A-08 | Bobが他ユーザーのロール割り当てを参照 | 0件 |
| A-09 | AliceがTenant A全員の割り当てを参照 | Tenant Aの全割り当てを取得 |
| A-10 | AliceがTenant Bの割り当てを参照 | 0件 |

##### セッション変数・プールテスト

| テスト | 操作 | 期待結果 |
|---|---|---|
| S-01 | 正しいtenant_id/user_idをSET LOCALしてSELECT | 対象ユーザーの権限で動作 |
| S-02 | tenant_id未設定 | テナント行を取得できない |
| S-03 | user_id未設定 | RBAC権限なし |
| S-04 | tenant_idとuser_idの組み合わせが不整合 | 権限判定はfalse。tenant_idのテナント内で権限を持たない |
| S-05 | COMMIT後にGUCを確認 | SET LOCAL前の状態に戻る |
| S-06 | ROLLBACK後にGUCを確認 | SET LOCAL前の状態に戻る |
| S-07 | 同じプール接続を別ユーザーで再利用 | 前リクエストのGUCが残らない |
| S-08 | トランザクション外でSET LOCAL | そのSQL文のトランザクション終了後に残らない |
| S-09 | 不正なUUID文字列を設定 | UUID castエラー |

##### 制約・エラー・関数テスト

| テスト | 操作 | 期待結果 |
|---|---|---|
| C-01 | 同一テナント内でusername重複 | UNIQUE違反 |
| C-02 | 別テナントで同じusername | 登録可能 |
| C-03 | 存在しない同一テナントuserをcreated_byに指定 | FK違反 |
| C-04 | `has_permission('document.read')` | Reader以上でtrue |
| C-05 | `has_permission('document.delete')` | Administratorのみtrue |
| C-06 | 未定義の権限名 | false |
| C-07 | RLSからhas_permissionを呼ぶ | 再帰エラーなし |
| C-08 | app_runtimeから関数実行 | 許可 |
| C-09 | app_runtimeから関数定義・テーブル所有権を変更 | 拒否 |
| C-10 | runtimeで許可されていないusers DMLを実行 | SQL権限エラー |

##### UPDATE/DELETEの確認上の注意

RLSでは、既存行に対する `USING` 条件を満たさない場合、UPDATE/DELETEの対象行が見えず、0件になることがあります。一方、INSERTやUPDATE後の行に対する `WITH CHECK` 違反はエラーになります。
またUPDATE文や `RETURNING` の形によってSELECT権限・SELECTポリシーも関係します。実際のSQLと結果を `sql/combined/06_runtime_tests.sql` で確認してください。

テストでは成功・0件・エラーを区別し、エラー時はSQLSTATEも記録します。アプリケーションはDBの詳細エラーをそのまま外部に返さないでください。

#### 性能検証

`sql/combined/07_performance.sql` では、同じ権限判定を `EXISTS` と件数集計型で比較するためのSQLと、RLS適用時の実行計画確認例を示します。

確認する点:

- `user_roles` の主キー `(tenant_id, user_id, role_id)` が権限判定に使われるか
- `role_permissions` の主キー `(role_id, permission_id)` が使われるか
- `permissions(name)` のUNIQUEインデックスが使われるか
- 逆引き用インデックスが実際の検索で必要か
- `has_permission()` の実行回数、実行計画、InitPlanの有無
- RLSあり/なし、データ量を変えた場合の差

`EXISTS` は存在確認に適した書き方ですが、常に他方式より速いとは限りません。実データ量と実行計画で判断してください。`EXPLAIN ANALYZE` はクエリを実行するため、更新系を試す場合はトランザクション内でROLLBACKしてください。

#### SQLファイル一覧と実行順

| ファイル | 内容 |
|---|---|
| `01_roles_and_schema.sql` | DBロールとスキーマ |
| `02_tables.sql` | テーブル・制約・インデックス |
| `03_privileges.sql` | テーブル所有者とruntime権限 |
| `04_functions_and_policies.sql` | GUC関数、権限判定関数、RLS |
| `05_seed.sql` | テストデータ |
| `06_runtime_tests.sql` | runtimeとして実行するテスト例 |
| `07_performance.sql` | 性能比較・EXPLAIN例 |

`06_runtime_tests.sql` と `07_performance.sql` は、セットアップ後に `app_runtime` として実行します。テストの一部は意図的にエラーを起こすため、ブロックごとに実行してください。

#### このサンプルの限界

- アプリケーションが設定するGUCの真正性はDBで検証していません。
- usersの作成・更新・削除、ロール/権限マスタの管理UIは対象外です。
- `app_owner` はNOLOGINですが強い所有者権限を持ちます。
- 制約エラーや処理時間からのサイドチャネルを完全には防ぎません。
- 実行計画・性能はデータ量、PostgreSQLバージョン、統計情報、環境に依存します。
- SQLファイルは初回構築向けで、マイグレーションツールによる変更管理は対象外です。

## テナント分離から段階的に設定する例の検討記録

以下は段階的に設定するSQL例に対応する、整理前の検討記録の日本語訳です。
テストは期待される動作であり、今回の整理で新たに実行した結果ではありません。
「ユーザーは1つのテナントに所属する」という前提は記録当時のものです。
SQL上のユーザーは`(tenant_id, id)`で識別され、異なるテナントで同じIDを使用できます。

### PostgreSQLのRLSによるテナント分離とRBAC

このサンプルは、PostgreSQLにおける2階層のアクセス制御を示します。

1. **テナント分離**: テナントは自分の行だけにアクセスできる。
2. **RBAC**: テナント境界の内側で、ロールと権限により操作をさらに制限する。

2つの段階は意図的に分けています。テナント分離は単独でも利用できます。
RBACの段階では、テナント内の広いアクセス許可を操作ごとの権限ポリシーに置き換えます。

#### 対象範囲と前提

- 複数のテナントが1つのPostgreSQLデータベースを共有する。
- このサンプルでは、ユーザーは1つのテナントに所属する。
- アプリケーションは共通の非所有者DBロール`app_runtime`で接続し、通常はコネクションプールを使う。
- トランザクション内で、アプリケーションは`app.tenant_id`を、
  RBACの段階ではさらに`app.user_id`を`SET LOCAL`で設定する。
- runtimeロールはテーブル所有者でもスーパーユーザーでもなく、`BYPASSRLS`を持たない。
- テナント間でデータを共有しない。他テナントのデータの参照・挿入・更新・削除は許可しない。
- テナント分離とユーザー認可は別の責務とする。`tenant_id`が最初の境界、RBACが2つ目の境界を定める。
- これは学習用のサンプルであり、完全な本番用のID管理やアプリケーションフレームワークではない。

PostgreSQL 13以降を前提とします。これらのバージョンでは`gen_random_uuid()`を標準で利用できます。

#### 設計の全体像

##### テナント分離

テナント固有のテーブルに`tenant_id`を持たせ、RLSポリシーで各操作を現在のテナントに制限します。
後からPERMISSIVEポリシーを追加してもテナント境界が広がらないよう、テナント条件を
**RESTRICTIVE**ポリシーにしています。

テナント分離の段階では、テナント内の全操作を許可するPERMISSIVEポリシーも作成し、
第1層を単独で確認できるようにします。RBACの段階ではその広いポリシーを削除し、
操作ごとの権限ポリシーに置き換えます。

##### テナント内のRBAC

| テーブル | 範囲 | 役割 |
|---|---|---|
| `roles` | 共通 | ロール定義 |
| `permissions` | 共通 | 権限定義 |
| `role_permissions` | 共通 | 各ロールに含まれる権限 |
| `user_roles` | テナント固有 | ユーザーへのロール割り当て |
| `users` | テナント固有 | ユーザー情報 |
| `documents` | テナント固有 | 業務データの例 |

ロールと権限は共通のマスタデータです。runtimeからは読み取り専用とし、変更は別の管理経路で行います。

`user_roles`にも`tenant_id`を含めます。意図的な冗長性ですが、
テナント単位のRLSを分かりやすく設定でき、複合外部キーで同一テナントのユーザーを
参照することも保証できます。

1人のユーザーには複数ロールを割り当てられます。権限はORで合算し、
割り当てられたロールのいずれかが権限を持てば十分です。拒否ルールは設けません。

##### 複合キーと情報漏洩

テナント固有のデータは複合主キーを使います。

- `users`: `(tenant_id, id)`
- `documents`: `(tenant_id, id)`
- `user_roles`: `(tenant_id, user_id, role_id)`

`users.username`の一意性は全体ではなくテナント内に限定します。
`documents.created_by`は`users`の`(tenant_id, id)`を参照します。

これにより、テナント間のグローバルな主キー衝突を避け、グローバルな一意制約を使う場合に
生じうる一意制約・外部キー由来のサイドチャネルの一部を回避できます。
ただし、エラー処理、処理時間、アプリケーションの挙動、その他の制約も確認が必要であり、
あらゆる情報漏洩経路がなくなるわけではありません。

#### DBロールと権限

スクリプトは次のロールを作成します。

- `app_owner`: サンプルのスキーマとオブジェクトの所有者。`NOLOGIN`。
- `app_runtime`: アプリケーションが使うログインロール。

runtimeは保護対象のテーブルを所有せず、`BYPASSRLS`を持たないようにします。
SQLにはパスワードを含めず、次のように対話的に設定します。

```text
\password app_runtime
```

想定するruntimeの権限は次のとおりです。

| オブジェクト | runtime権限 |
|---|---|
| `tenants` | なし |
| `users` | `SELECT` |
| `user_roles` | `SELECT`、`INSERT`、`DELETE`。`UPDATE`はなし |
| `documents` | `SELECT`、`INSERT`、`UPDATE`、`DELETE` |
| `roles`、`permissions`、`role_permissions` | `SELECT` |

ユーザーの作成・ライフサイクル管理は対象外であり、別の管理経路を想定しています。

#### セッションコンテキストとコネクションプール

アプリケーションのトランザクション開始時にテナントとユーザーを設定します。

```sql
BEGIN;
SET LOCAL app.tenant_id = '00000000-0000-0000-0000-000000000001';
SET LOCAL app.user_id   = '10000000-0000-0000-0000-000000000001';

-- Application statements run here.

COMMIT;
```

`SET LOCAL`はCOMMITまたはROLLBACKまで有効です。プール接続ではリクエストの識別情報に
セッション単位の`SET`を使わず、コンテキストを使う文を同じトランザクション内で実行します。

トランザクション単位のプーリングは、関連する文を1つのトランザクションに収めれば利用できます。
文単位のプーリングは、この複数文のトランザクション方式には適しません。

`SET LOCAL`は値の有効期間を制御しますが、その値の真正性は保証しません。すべてのリクエストが
共通の`app_runtime`を使うため、アプリケーションサーバーは信頼境界の一部です。
SQLインジェクションやこのロールによる任意SQL実行により、別テナントのコンテキストを設定される可能性があります。
署名済みコンテキストの検証やユーザーごとのDB IDなど、より強い認証方法は別の設計であり、
この例には実装されていません。

#### 権限モデル

サンプルの権限は次のとおりです。

- `document.read`
- `document.create`
- `document.update`
- `document.delete`
- `user.read`
- `user.role.read`
- `user.role.assign`

初期ロールは次のとおりです。

| ロール | 権限 |
|---|---|
| Reader | `document.read` |
| Editor | `document.read`、`document.create`、`document.update` |
| Administrator | 7つの権限すべて |

`user.role.read`があれば現在のテナント内の全ユーザーのロール割り当てを参照できます。
なければ自分の割り当てだけを参照できます。

`user.role.assign`は同一テナントの**他のユーザー**へのロール追加・解除を許可します。
自分自身の変更は禁止します。Administratorは他のユーザーにAdministratorを付与できます。
`user_roles`にUPDATE権限やポリシーは設けず、INSERTとDELETEで割り当てを表します。

初期ポリシーでは、自分の行を含めて`users`の参照に`user.read`が必要です。
自分の行の参照を例外として認めるかは未決事項です。

#### `SECURITY DEFINER`の権限判定関数

`app.has_permission(text)`は`SECURITY DEFINER`のSQL関数です。`EXISTS`を使い、
現在のテナント・ユーザー、割り当てられたロール、権限を確認します。

関数は`app_owner`が所有します。`user_roles`では`FORCE ROW LEVEL SECURITY`を設定しないため、
テーブル所有者は関数の評価時にRLSを迂回できます。これにより、`user_roles`の
SELECTポリシーが`app.has_permission()`を呼ぶ場合のポリシー再帰を避けます。

サンプルに含まれる主な安全対策は次のとおりです。

- `search_path`を`pg_catalog, app`に固定する。
- テーブルをスキーマ修飾する。
- `PUBLIC`から`EXECUTE`を剥奪する。
- `app_runtime`に明示的に`EXECUTE`を付与する。
- 関数所有者はスーパーユーザーではなく、`BYPASSRLS`を持たない。

`SECURITY DEFINER`が自動的にRLSを迂回するわけではありません。
ここでの挙動は、関数所有者が`user_roles`の所有者であり、そのテーブルにFORCEがないことに依存します。
より厳格な環境では、一般のオブジェクト所有者とは別のNOLOGIN関数所有者を使うことも検討できます。

`app.has_permission()`は`users`テーブルを参照しません。2つの設定値を`user_roles`に
組み合わせて照合し、割り当てがなければ`false`を返します。`app.user_id`が
`app.tenant_id`に所属するかを別関数で検証する仕組みはありません。
真正なコンテキストを設定する責任はアプリケーションにあります。

#### テスト用のユーザーと期待する動作

初期データは次のとおりです。

- Tenant A: Alice（Administrator）、Bob（Reader）、Carol（Reader + Editor）
- Tenant B: Dave（Administrator）
- Tenant Aのドキュメント: Aliceが作成したA1、Bobが作成したA2
- Tenant Bのドキュメント: Daveが作成したB1

ドキュメントに対する期待権限は次のとおりです。

| 操作 | Alice（A） | Bob（A） | Carol（A） | Dave（B） |
|---|---|---|---|---|
| SELECT | 許可 | 許可 | 許可 | 許可 |
| INSERT | 許可 | 拒否 | 許可 | 許可 |
| UPDATE | 許可 | 拒否 | 許可 | 許可 |
| DELETE | 許可 | 拒否 | 拒否 | 許可 |

各ユーザーは自分のテナント内でのみ操作します。テナントを越えて付与された権限ではありません。

ロール割り当てについての期待結果は次のとおりです。

- AliceはBobにEditorを付与できる。
- Aliceは自分自身のロール割り当てを変更できない。
- Bobはロールを付与・解除できない。
- AliceはTenant Aの他のユーザーにAdministratorを付与できる。
- 他テナントの割り当ては`user_roles`を使って変更できない。

##### RLSの結果の違い

- `USING`で除外された行は通常SELECTから見えず、その行だけを対象とするUPDATEやDELETEは0件になる。
- INSERTまたはUPDATE後の行が`WITH CHECK`に拒否されるとエラーになる。
- 外部キーや一意制約のエラーは、設計によっては情報を漏らす可能性がある。
  複合キーは一部のケースを減らすが、すべてのエラーを区別不能にはしない。
- UPDATE、WHERE、RETURNINGにはSELECT権限やSELECTポリシーが関係する場合がある。
  アプリケーションで使うSQL文を確認する。

SQLのテストファイルは実行例であり、期待結果をコメントに記載しています。
意図したエラーが後続のテストを中断しないよう、エラーになるケースは個別またはセーブポイント内で実行します。

#### 性能に関する考慮事項

`app.has_permission()`は存在確認を表す`EXISTS`を使用し、条件に合う行を見つけると
探索を終了できる場合があります。ただし、JOINや集計より常に速い保証はありません。
代表的なデータと`EXPLAIN (ANALYZE, BUFFERS)`で比較します。

主キーは主な検索方向を支えます。

- `user_roles(tenant_id, user_id, role_id)`
- `role_permissions(role_id, permission_id)`
- `permissions(name)`の一意制約

次の逆引きインデックスは候補であり、常に必要というわけではありません。

- `user_roles(role_id, user_id)`
- `role_permissions(permission_id, role_id)`
- `documents(tenant_id, created_by)`

実際のクエリ計画と負荷に基づいて残すか削除するか判断します。`STABLE`は文のスナップショット内で
関数が安定していることを意味し、1回だけ評価される保証ではありません。
SQL関数のインライン化、InitPlan、ポリシーの行ごとの評価を実際の計画で確認します。
更新系の`EXPLAIN ANALYZE`はトランザクション内で実行し、ROLLBACKします。

#### 実行順序

`01`〜`09`はDB管理者または適切なオブジェクト所有者権限で実行します。
テストは各トランザクション内に必要なコンテキストを設定し、`app_runtime`として実行します。
ファイルは[sql](./sql/)にあります。

##### テナント分離の段階

1. `01_roles_and_schema.sql`
2. `02_tenant_tables.sql`
3. `03_tenant_privileges.sql`
4. `04_tenant_isolation.sql`
5. `05_tenant_seed.sql`
6. `10_tenant_tests.sql`

##### RBACの段階

1. `06_rbac_tables.sql`
2. `07_rbac_privileges.sql`
3. `08_rbac_functions_and_policies.sql`
4. `09_rbac_seed.sql`
5. `11_rbac_tests.sql`
6. `12_performance.sql`

シードには再現可能な固定UUIDを使っています。初期状態のサンプルDBで1回実行します。
スクリプトは学習順序を示すためのものであり、完全に冪等なマイグレーションではありません。

#### 未決事項

以下は最終的な制限ではなく、意図的に残した未決事項です。

1. アプリケーションが真正なコンテキストを設定すると信頼してよいか、DBで署名を検証するか。
2. `SECURITY DEFINER`関数の所有者に`app_owner`を使うか、専用のNOLOGINロールを使うか。
3. `user.read`を持たないユーザーにも、自分の`users`行の参照を許可するか。
4. 別の関数所有者構成により、`user_roles`にFORCE RLSを設定できるか。
5. ユーザーの作成・更新・削除をどの管理経路で行うか。
6. 共通ロール・権限・対応表をどの管理経路で管理するか。
7. `documents.updated_at`をトリガーで更新するか。
8. アプリケーションの`UPDATE ... WHERE ... RETURNING`に必要なSELECTポリシー・権限は何か。
9. どの逆引きインデックスや権限判定方式が実測上必要か。
10. サンプルの正式な対象とするPostgreSQLのメジャーバージョンをどれにするか。
11. pgTAPなどの自動テストフレームワークを使うか。

#### 今後の実験

- 同一テナント内でユーザー名を重複させた場合と、異なるテナントで重複させた場合を比較する。
- テナントの複合キーと、グローバルな一意キーに`UNIQUE (tenant_id, id)`を加える方式を比較する。
- `EXISTS`、JOIN、その他の権限判定方式の実行計画を確認する。
- `SECURITY DEFINER`と`SECURITY INVOKER`を比較し、RLSの再帰を観察する。
- 実際のプール設定でCOMMITとROLLBACKの両方について`SET LOCAL`の解除を確認する。
- SQLSTATEを記録し、DBの生のエラー詳細はAPIクライアントに直接返さない。
