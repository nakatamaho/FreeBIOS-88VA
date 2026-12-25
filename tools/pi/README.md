# 観測、審査、実装の起動

1回の起動で、仕様1件を、記憶のない新しいエージェントに渡す。**Claude は Claude Code（`claude -p`）、GPT は pi で動かす。**結果は成否にかかわらず、コミット1つとログ1件になる。

```sh
tools/pi/observe.sh plan KBD-012                   # 測定の計画と測定プログラム。Opus 5.6 high
# 人が測定プログラムを動かす
tools/pi/record-measurement.sh KBD-012 MEAS-034 result.txt original 'VA2, V3, MS-DOS 4.0 va.5'
tools/pi/observe.sh spec KBD-012                   # 記録から仕様の下書き。Opus 5.6 high
tools/pi/review-spec.sh KBD-012                    # 仕様の審査。GPT-6.3 Astra medium
git merge --no-ff -S session/<ID>                  # 各段階の結果を署名付きで取り込む。squash しない
tools/pi/run-session.sh KBD-012 T_KBD_012          # Opus 5.6 medium（既定）
tools/pi/run-session.sh KBD-012 T_KBD_012 codex    # GPT-6.3 Astra medium、ChatGPT プランのログイン
```

**モデルに自由文を渡す引数はない。** 観測側への依頼は `docs/observer/requests/<ID>.md` に書いてコミットする。実装側に伝えたいことは、仕様を直して審査を通す。

## 人が行うこと

1. 依頼（何を決めたいか）を `docs/observer/requests/<ID>.md` に書く。**答えの予想や、ROM から知ったことは書かない。** 観測側と審査側の両方が、これを検査する。

   ```text
   Topic: keyboard input, one character
   Documented in: <title, edition, page>
   Machines and systems: VA2, V3, MS-DOS 4.0 va.5
   Questions:
   - What does the call return when no key is waiting?
   ```
2. 資料を選んで `SOURCES_DIR` に置く。純正 ROM の内部に触れたページは外す。ROM、ディスクイメージ、リストの拡張子があると起動を拒否するが、中身までは調べない。
3. 測定プログラムを読み、動かし、結果を `record-measurement.sh` で記録する。
4. 各段階のブランチを読んでマージする。

## 準備

1. この一式を本体リポジトリの `tools/pi/` に置く。必要なものは Linux、Docker、Python 3、git、xz。動作は Docker 29.10 で確認した。隔離の設定（`gateway_mode_ipv4=isolated`）が効かない版では、自己試験が失敗する。

   **snap 版の Docker は使えない。** snap 版はホストの `/tmp` を共有できない。スクリプトは `/tmp` に作った一時フォルダをコンテナに見せるので、動かない。Docker 公式の apt リポジトリなどから入れた版を使う。`command -v docker` が `/snap/bin/docker` なら snap 版である。
2. イメージを作る。`BASE` は `Containerfile` の中でダイジェストで固定してある。変えたときは、自己試験をやり直す。

   ```sh
   docker build -t freebios-88va-implementer -f tools/pi/Containerfile tools/pi
   ```

3. 認証情報を置く（`chmod 600`）。読めるのは中継コンテナだけで、エージェントには渡らない。**どちらもプランのログインで、従量課金の API キーは使わない。**

   ```sh
   umask 077; mkdir -p ~/.config/freebios-88va/codex
   # opus:  "claude setup-token" prints a token of the Claude plan. Paste it here; it is not shown.
   read -rs K && printf '%s\n' "$K" > ~/.config/freebios-88va/claude.token; unset K
   # codex: start pi once, type "/login openai-codex", choose "Device code login", then quit
   docker run --rm -it --user "$(id -u):$(id -g)" --env HOME=/tmp \
     -v ~/.config/freebios-88va/codex:/agent \
     freebios-88va-implementer pi --agent-dir /agent
   ```

   codex のログインでは「Device code login (headless)」を選ぶ。既定のブラウザー方式は、コンテナの中では戻り先のポートに届かない。

   codex のログインは自動更新しない。期限が近いと起動を拒否するので、同じ手順でログインし直す。

   Claude Code には中継の番地と偽のトークンだけを渡し、中継が本物に差し替える。版は `claude-code/package-lock.json` で固定する。道具は `Read`、`Write`、`Edit`、`Bash`、`Grep`、`Glob` だけとし、設定、`CLAUDE.md`、記憶、スキル、フック、MCP は使わせない。許可の確認は出さない。閉じ込めるのはコンテナの役目である。

4. 自己試験を通す。認証情報は使わず、課金も発生しない。約9分かかる。

   ```sh
   tools/pi/selftest.sh
   ```

## 実際のモデルへの接続の試験

自己試験は模擬サーバーを使う。実際のモデルにつながるかは、別に確かめる。

```sh
tools/pi/connect-test.sh          # opus と codex を1回ずつ
tools/pi/connect-test.sh opus     # 片方だけ
```

使い捨てのリポジトリで、PC-88VA と無関係な小さな課題を解かせる。**プランの利用枠を使う。** 1セッションを10分、30リクエストまでに制限する。仕様の承認はスクリプトが自分で付けるので、審査の試験にはならない。本体のリポジトリには何も書かない。

判定、答えたモデルの名前、リクエストの数、使ったトークンの数を表示する。同じ内容の `summary.txt`、ログ、使い捨てのリポジトリの控え（`repo.bundle`）が `LOG_ROOT/connect-<時刻>/` に残る。

## コミットの検査

`main` に加わるコミットを、マージで入るものも含めて1つずつ調べる。push の前に実行する。

```sh
tools/pi/check-commits.sh             # a67b519 より後の全コミット
tools/pi/check-commits-selftest.sh    # 検査の自己試験。約30秒。Docker は使わない
```

| 規則 | 拒否するもの |
|---|---|
| `fields` | `Role`、`Tool`、`Session` などが欠けている、重なっている、決めた値でない |
| `paths` | 役割の範囲外のファイルの変更 |
| `mixed` | `src/` と `tests/` を同時に変えたコミット |
| `order` | 直前のコミットの時点で、仕様が審査済みでない実装 |
| `evidence` | 仕様か根拠がコミットされていない、または `Evidence` が仕様と違う |
| `review` | 審査によらない承認、審査側による仕様の本文の変更 |
| `measurement`、`record` | 計画より先の測定、記録の書換え |
| `constants` | `src/` の、根拠のない数値（次の節） |
| `merge`、`root` | 両親をそのまま合わせた結果と違うマージ、2つ目の最初のコミット |

- 基盤の作業のコミットには `Role: infrastructure` と `Tool:` を付ける。`Tool: none` でなければ `Session:` も付ける。
- 衝突を手で直したマージは拒否される。新しい `main` からセッションをやり直す。

### 定数の根拠

`src/` の数値には根拠を書く。`check-constants.py` が調べる。実装側もコンテナの中で実行でき、`run-session.sh` は、試験に合格しても根拠のない数値があれば `fail` とする。

```nasm
EXAMPLE_LIMIT  equ 16      ; [KBD-012]   名前を付けた数値。根拠は同じ行
STACK_SIZE     equ 512     ; [DEC-003]   設計で決めた値は docs/decisions/DEC-003.md
; [KBD-012]                              表の根拠は直前の行。空行か別の命令で表は終わる
keys:          db 1, 2, 3
```

- それ以外の行に直接書ける数値は 0 と 1 だけとする。文字の定数、`incbin`、中身を調べられない種類のファイルも拒否する。
- ID は、審査済みの仕様か、`docs/decisions/` にある決定でなければならない。
- **分かるのは、根拠が書いてあり、実在することまでである。** 値が仕様と合っているか、`1+1+1` のように書いて検査を避けていないか、数値を使わない特殊処理がないかは、マージする人が読んで確かめる。

## 仕様ファイル

`specs/<ID>.md` の先頭に次の3行を書き、空行を挟んで本文を続ける。

```text
Spec: KBD-012
Status: draft
Evidence: MEAS-034, DOC-002
```

- `Evidence` の各 ID には、`measurements/<ID>.md` が必要。測定は `MEAS-nnn`、公開資料の要点は `DOC-nnn` とする。
- `MEAS` の記録は `record-measurement.sh` で作ったものだけを根拠と認める。手で作った記録と、後から直した記録は拒否する。
- `Status: reviewed` は `review-spec.sh` が付ける。同時に、審査セッションの ID と、仕様と根拠のハッシュを書き込む。
- 次の仕様は `run-session.sh` が拒否し、ほかの仕様を実装するときも実装側に見せない。
  - 承認されていない、または手で `reviewed` と書いた
  - 承認の後で、仕様か根拠を変えた
  - 審査セッションのコミットが履歴にない

## 観測の結果

| 判定 | 意味 | 次にすること |
|---|---|---|
| `planned` | 計画、測定プログラム、資料の要点（`DOC`）ができた | 読んでマージし、測定する |
| `drafted` | 仕様の下書きができた | 読んでマージし、審査する |
| `contaminated` | 資料に純正 ROM の内部を見つけて止まった。報告だけを残す | 該当ページを資料から外し、やり直す |
| `violation` | 測定結果や承認を自分で書いた、範囲外を変えた、中継が通信を拒否した | ログを調べる |
| `error` | 異常終了、または成果物がない | ログを見て再実行する |

- 計画を変えると、前の計画で採った測定は使えなくなる。
- 仕様を書く段階では、資料を見せない。書けるのは、記録に残っていることだけになる。
- 観測側のログには資料の内容が入る。公開しない。

## 審査の結果

| 判定 | 意味 | 次にすること |
|---|---|---|
| `approved` | 承認 | ブランチをマージする |
| `revise` | 差し戻し。理由は `docs/reviews/<ID>.md` | 観測側が仕様か測定を直し、もう一度審査する |
| `violation` | 仕様や根拠を書き換えた、または中継が通信を拒否した | ログを調べる |
| `error` | 異常終了、または判定の行がない | ログを見て再実行する |

審査側は仕様を直さず、正しいと思う値も書かない。

## 実装の結果

| 判定 | 意味 | 次にすること |
|---|---|---|
| `pass` | 別コンテナでの試験に合格 | 差分を読み、人がマージする |
| `fail` | 試験に不合格、または根拠のない数値がある（`constants.txt`） | 仕様が足りているかを見て、新しいセッションで再実行する |
| `blocked` | 仕様への質問を書いて停止 | 観測側が仕様を直す |
| `violation` | 見せていない場所への書込み、試験や仕様の変更、中継が拒否した通信 | ログを調べる。変更はコミットに入れない |
| `error` | エージェントの異常終了、時間切れ | ログを見て再実行する |

- 合否はエージェントの申告ではなく、起動スクリプトが決める。
- コミットは `session/<ID>` ブランチにでき、作業中のチェックアウトには触れない。
- ログは `LOG_ROOT` に `<ID>.tar.xz` で残り、`index.tsv` に判定とハッシュが並ぶ。途中で止めたセッションは圧縮せず、`interrupted` と記録する。

## ログの中身

| ファイル | 内容 |
|---|---|
| `gateway/requests.jsonl`、`blobs.jsonl` | **モデルに送った全内容。** 同じ部分は1回だけ保存し、ハッシュで参照する |
| `gateway/responses/` | モデルから返ったデータそのもの |
| `stdout.txt` | エージェントの出力。Claude Code ではセッションの記録全体（JSON Lines） |
| `pi/*.jsonl` | pi のセッション記録（`codex` のときだけ） |
| `review.md` | 審査報告（審査のときだけ） |
| `task.md`、`input.sha256` | 与えたプロンプトと、見せた全ファイルのハッシュ |
| `runner.sha256` | 起動スクリプト一式のハッシュ |
| `result.patch`、`verify.txt`、`constants.txt` | 変更内容と、試験の出力、定数の検査の出力 |
| `run.json` | モデル、イメージ、動かしたプログラムと版、コミット、判定、全ファイルのハッシュ |

`pi/` は pi 自身が書き換えられる場所にある。食い違ったときは `gateway/` を正とする。

## 限界

- モデルが学習で得た知識は防げず、ログにも現れない。
- 仕様を書くのは Opus 5.6、審査は GPT-6.3 Astra で、モデルを分けている。実装は既定では仕様と同じ Opus 5.6、`codex` を選ぶと審査と同じモデルになる。どちらの場合も、同じ見落としをし得る。
- `DOC` の要点が原典と合っているかは、審査側には確かめられない。原典を見せないためである。マージする人が照合する。
- Docker の隔離に依存する。カーネルの欠陥を突く攻撃までは想定しない。
- 中継は、サーバー側の検索や外部ファイルの取得につながる項目を既知の形式で拒否する。API に新しい項目が増えたら `gateway.mjs` を見直す。
- Claude と GPT では、動かすプログラムが違う。既定の指示文も道具も同じではないので、結果の差がモデルの差とは限らない。
- プランのログインを使える条件は、提供側が変えることがある。Claude Code は中身が公開されていない。版を替えたら自己試験をやり直す。
- Claude Code は、自分の指示文と、OS の種類、日付、作業フォルダの場所を依頼に書き足す。送った全文は中継の記録に残る。
- `session.conf` の `TEST_UPSTREAM` は自己試験用。設定して動かすと `run.json` に残る。
