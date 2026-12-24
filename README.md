# FreeBIOS-88VA

Free (2-clause BSD), clean-room firmware for the NEC PC-88VA: BIOS and V3 BASIC.
**Status: planning. There is no usable firmware yet.**

FreeBIOS-88VA は、PC-88VA のファームウェア（BIOS と V3 BASIC）を独立に実装し、2-clause BSD ライセンスで公開するプロジェクトです。**まだ動くファームウェアはありません。**

純正 ROM のコードは読みません。根拠にするのは、公開された技術資料と、外部から観測した動作だけです。NEC とは関係のない、非公式のプロジェクトです。

## 目標

エミュレータだけでなく、実機で動くことを条件とします。本体も拡張ボードも改造しません。

| 段階 | ファームウェアの置き場所 | 使うもの | 位置づけ |
|---|---|---|---|
| 1 | コンベンショナルメモリの 512–640 KiB | メルコ EMJ 系ボードのバンク方式 | 出発点 |
| 2 | UMB | 同じ EMJ 系ボードの EMS 方式 | **目標** |

- 段階2では、コンベンショナルメモリを DOS とアプリケーションに空けられます。
- どちらの段階でも、電源投入時には純正 ROM が動き、その後で本ファームウェアが入口を引き継ぎます。
- 対象の OS は MS-DOS 4.0 の PC-88VA 版と PC-Engine 1.1 です。

## 開発の方法

**開発経路そのものを、クリーンルーム実装の証拠にします。** 担当を分け、情報は一方向にだけ流します。

```text
request -> plan -> measurement -> specification -> review -> implementation -> test
person     AI      person         AI               another   AI                script
                                                   AI model
```

- 実装側が見るのは、審査を通った仕様だけです。純正 ROM、測定の記録、エミュレータのソースは見ません。
- 担当した人とモデル、根拠、セッション、ログのハッシュを、コミットごとに記録します。失敗した試行も残します。
- 実装側の AI は、毎回記憶のない状態で、隔離されたコンテナの中で動きます。

開発を始める前に誰が何を見ていたかは、[PROVENANCE.md](PROVENANCE.md) に書いてあります。手順は [tools/pi/README.md](tools/pi/README.md) にあります。

## 中身

| 場所 | 内容 |
|---|---|
| `specs/` | 仕様。`Status: reviewed` のものだけを実装する |
| `src/` | 実装 |
| `tests/` | 適合試験。`make test TEST=<ID>` で実行する |
| `docs/decisions/`、`docs/failures/`、`docs/questions/` | 設計の決定、うまくいかなかった方法、仕様への質問 |
| `docs/observer/`、`docs/reviews/`、`probes/`、`measurements/` | 観測と審査の資料。**実装する人は読まないでください** |
| `tools/pi/` | 観測、審査、実装の起動と記録 |

## 参加するとき

- 純正 ROM のコードを読んだことがある人は、`src/` と `specs/` を書けません。測定で協力できます。
- 純正 ROM、逆アセンブル、市販ディスクのイメージ、吸い出した字形は、Issue にも Pull Request にも載せないでください。
- GPL・LGPL のコードは取り込みません。

## ライセンス

[2-clause BSD](LICENSE)。

2000年代初めの x86 用 FreeBIOS（現在の coreboot の元）とは関係がありません。
