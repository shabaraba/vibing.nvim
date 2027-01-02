---@class Vibing.Application.CompletionNotifier
---A が B にリクエストを送ったという事実そのものを購読の登録として扱い、B が応答を終えたら
---A に「B が止まった、読みに行け」とだけ伝える。
---
---エージェント（CLIプロセス）はターンが終われば死ぬので、待ち受けはできない。受け取り方は
---「A に新しいターンを起こす」しかなく、それがこの設計。B から A への質問も、B が A に
---`nvim_chat_send_message` を呼ぶだけで同じ経路に乗る。
---
---**配達そのものは `message_queue.lua` が持つ。** ここが持つのは購読（`edges`）と暴走抑止
---（`round_trips` / `wakes`）だけで、どれもインメモリのみ。Neovim が落ちればワーカーチャットも
---道連れなので、`pending-resume.json` のような永続化に意味がない。
---
---**`chat_notifications.enabled` が塞ぐのは watchdog だけ。** 質問・承認待ち・エラーで止まった
---チャットは自分では報告できない（ターンごと kill されるか失敗して終わるので、規約どおり
---`nvim_chat_send_message` を呼ぶ機会が無い）うえ、外から誰かが動かさないかぎり二度と走らない。
---その通知までオプトインの裏に置くと、既定の設定ではワーカーが承認プロンプトに座った瞬間に
---ツリーが黙って止まる。だからその止まり方だけは設定に依らず配る。設定が決めるのは
---「普通に止まっただけのチャットについて vibing.nvim が自発的に声をかけるか」で、そちらは
---トークンを無断で使うのでオプトインのまま。
local M = {}

local notify = require("vibing.core.utils.notify")
local MessageQueue = require("vibing.application.chat.message_queue")

local AUGROUP = "VibingCompletionNotifier"
local DEFAULT_MAX_ROUND_TRIPS = 8
local DEFAULT_MAX_WAKES = 50

---edges[to_bufnr][from_bufnr] = true。
---「to_bufnr が終わったら from_bufnr に知らせる」を表す
---@type table<number, table<number, boolean>>
local edges = {}

---reported[from_bufnr][to_bufnr] = from が to に自分から送った。
---「次に from が止まったときの watchdog は冗長」を表す、エッジとは別の一時マーク
---@type table<number, table<number, boolean>>
local reported = {}

---round_trips[lo][hi] = 手動送信を挟まずに (lo, hi) の2チャット間で配達された通知の回数。
---キーは無向ペアに正規化する（lo < hi）: 止めたいのは A⇄B の往復そのものなので、方向ごとに
---分けると A→B と B→A が別々の予算を持ち、上限が実質2倍になる
---@type table<number, table<number, number>>
local round_trips = {}

---手動送信を挟まずにこの Neovim で配達を行った回数
---@type number
local wakes = 0

---並列度上限のせいで配達を見送った宛先。枠が空いたときに配り直す対象そのもの。
---
---「キューが空でない宛先」で代用してはいけない。配達が断られる理由は上限のほかにもあり
---（送信が失敗した、ユーザーが下書きを書いている）、それらを同じイベントで即座に試し直すのは
---ただの二度打ちになる。上限だけは「他のターンが終われば解ける」ので、その1つだけを覚える
---@type table<number, boolean>
local held_by_limit = {}

---@return {enabled: boolean, max_round_trips: number?, max_wakes: number?}
local function settings()
  local config = require("vibing.config").get()
  return (config and vim.tbl_get(config, "automation", "orchestration", "notifications")) or { enabled = false }
end

---無向ペアを lo < hi に正規化する
---@param a number
---@param b number
---@return number lo
---@return number hi
local function pair_of(a, b)
  if a > b then
    return b, a
  end
  return a, b
end

---@param a number
---@param b number
---@return number
local function trips_between(a, b)
  local lo, hi = pair_of(a, b)
  local partners = round_trips[lo]
  return partners and partners[hi] or 0
end

---@param a number
---@param b number
local function record_trip(a, b)
  local lo, hi = pair_of(a, b)
  round_trips[lo] = round_trips[lo] or {}
  round_trips[lo][hi] = (round_trips[lo][hi] or 0) + 1
end

---bufnr が関わるペアのカウンタを全て捨てる
---
---空になった内側のテーブルはキーごと消す。残すと `round_trips` が `next()` で真のまま0件を
---抱えることになり、`M.forget` の早期returnが以降ずっと素通りしなくなる
---@param bufnr number
local function drop_pairs_of(bufnr)
  round_trips[bufnr] = nil
  for partner, partners in pairs(round_trips) do
    partners[bufnr] = nil
    if next(partners) == nil then
      round_trips[partner] = nil
    end
  end
end

---自分宛キューを流し、配達できたぶんだけ暴走抑止のカウンタを上げる
---
---「配達したら上げる」を関数にしてあるのは、`on_response_done` に呼び出し箇所が2つあるため。
---どちらかで書き忘れると上限が黙って連鎖を止められなくなる
---
---並列度上限はここで見る。配達は新しいターンを起こすことそのものなので、機械が始める送信の
---うち「本数を増やす」のはこれと `nvim_chat_send_message` の2つしかない。見送っても捨てないので、
---キューはそのまま残り `retry_held` が枠の空いた瞬間に配り直す
---@param bufnr number
---@return boolean restarted
---@return boolean held 並列度上限のため配達を見送った（＝まだ用件を抱えている）
local function drain(bufnr)
  if MessageQueue.has_pending(bufnr) and require("vibing.application.chat.concurrency").at_capacity() then
    held_by_limit[bufnr] = true
    return false, true
  end
  held_by_limit[bufnr] = nil

  local restarted, delivered = MessageQueue.flush(bufnr)
  if delivered then
    -- 配られた通知1件ごとに、そのペアの往復が1回進む。全体予算のほうは「起床」の数なので、
    -- 3件が1通に合流した配達でも消費は1（相手が走るターンは1本）。本文だけを配った場合も
    -- 起床は起きているので、`delivered` が空でもここは通る
    for _, done_bufnr in ipairs(delivered) do
      record_trip(bufnr, done_bufnr)
    end
    wakes = wakes + 1
  end
  return restarted, false
end

---見送られた配達を1件ぶん配り直す
---
---見送りの理由は2つあり、解ける合図もそれぞれ違う（並列度上限ならターンの終了、下書きなら
---`draft_hold` が見張るバッファの変更）が、**配り直しそのものは同じ**なので1つにまとめてある。
---
---`draft_hold` が生の `MessageQueue.flush` を呼ばずここを通るのは暴走抑止のカウンタのため。
---`wakes` と `round_trips` を進めるのは `drain` だけなので、素通りさせると下書き越しに起こされた
---配達だけがペアの往復予算を使わずに済むことになる
---@param bufnr number
---@return boolean restarted
function M.retry_delivery(bufnr)
  -- 配達できた相手は再稼働したので、直前に自分から送ったものは最終報告ではなかった。
  -- `on_response_done` の分岐1と同じ後始末
  local restarted = drain(bufnr)
  if restarted then
    reported[bufnr] = nil
  end
  return restarted
end

---並列度上限で見送られたキューを配り直す
---
---上限を解くのはターンの終了だけなので、完了イベントがそのまま「枠が空いた」の合図になる。
---別の合図（タイマー等）を持たないのはそのため。
---
---上限を使っていなければ `held_by_limit` は空のままなので、既定では `next()` 1回で終わる。
---反復中に `drain` が触るのは、いま見ているキー自身の削除か再設定だけ（新しいキーは増えない）
---@param except_bufnr number この tick で自分の分は既に試したので飛ばす
local function retry_held(except_bufnr)
  for to_bufnr in pairs(held_by_limit) do
    if to_bufnr ~= except_bufnr then
      M.retry_delivery(to_bufnr)
    end
  end
end

---bufnr が「自分の完了を待っている相手」以外の誰かの完了を待っているか
---
---`edges[*][bufnr]` は「bufnr が送信した相手が、まだ完了を返していない」を意味する。
---残っているあいだ bufnr は待ち合わせ中で、そのターン終了は完了ではなく中間停止。
---
---**自分の購読者を除くのが要点。** `on_sent` は送信者を受信者の購読者にするので、素直に数えると
---「自分が送った相手」が全部「待っている相手」になる。相手が自分の完了を待っているなら、そこで
---自分の完了を保留すると互いに待ち合って永久に止まる（#651）。
---
---**`subscribe` が報告のエッジを張らなくなってもこれは消さない。** 向きが判らない送信
---（frontmatter にリンクが無い、バッファに名前が無い）は今も `Request` として張られるので、
---その報告が作る逆向きエッジを受け止めるのはここだけ。取りこぼしの代償は相互待ち＝永久停止で、
---この除外が防いでいる不具合のほうが重い
---
---逆引きの索引は持たずに走査する。エッジ数はチャット数と同じオーダーで、`forget()` も
---同じ走査をしている。二重管理を増やすほうが、ここでは高くつく
---@param bufnr number
---@return boolean
local function is_waiting_on_others(bufnr)
  local my_subscribers = edges[bufnr] or {}
  for to_bufnr, subscribers in pairs(edges) do
    if subscribers[bufnr] ~= nil and my_subscribers[to_bufnr] == nil then
      return true
    end
  end
  return false
end

---自力では抜けられない止まり方をしたか。したならその理由
---
---ワーカーのバッファは誰も見ていない。質問・承認待ち・エラーで止まったチャットは、外から
---誰かが動かさないかぎり二度と走らない — しかも**そのチャット自身は報告できない**。3つとも
---ターンが kill されるか失敗して終わるので、規約どおり `nvim_chat_send_message` で報告する
---機会がそもそも無い。だからこの止まり方だけは、親に届く経路が watchdog しかない。
---
---読むのは `ChatBuffer:get_stop_reason()` そのもので、`chat_status` の語彙ではない。
---あちらは `responding` / `idle` を混ぜた MCP 向けの合成なので、経由すると「この2つには
---一致してはいけない」という知識をここに持つことになり、停止理由が増えたときに黙って
---「対応不要」に分類する。理由が非nilかどうかだけを見れば、増えた理由は自動的に発火側に入る。
---
---バッファが取れない場合は nil でよい。そこに至るのは既に消えたバッファで、`forget()` が
---`BufDelete` でエッジごと落としているので保留するものが残っていない
---@param bufnr number
---@return string? reason `ChatBuffer:get_stop_reason()` の値
local function stop_reason_of(bufnr)
  local chat_buf = require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
  if not chat_buf then
    return nil
  end
  return chat_buf:get_stop_reason()
end

---使用量リミットで止まり、リセット後に自分で次のターンを始めるチャットか。理由は
---handbook/architecture/orchestration.md → "A parked stop does not consume the subscription"
---@param bufnr number
---@return boolean
local function is_parked_on_limit(bufnr)
  local chat_buf = require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
  return chat_buf ~= nil and chat_buf:is_parked_on_limit()
end

---並列度上限のせいで積まれた本文を、枠が空いたときの配り直し対象にする
---
---`drain` が自分で見送った分は自分で覚えるが、`queue_if_busy` は配達を試す前に積むので
---ここを通らない。しかも積まれた理由が上限のときの宛先は **idle でありうる** — 自分の完了
---イベントは二度と来ないので、誰かが配り直さなければその本文は永久に届かない
---@param bufnr number
function M.hold_for_capacity(bufnr)
  held_by_limit[bufnr] = true
end

---A が B に送ったことを購読として記録する
---
---**`enabled` はここでは見ない。** エッジは配達の前提であって配達そのものではなく、
---`chat_notifications.enabled` が決めるのは「普通に止まっただけのチャットについて
---vibing.nvim が自発的に通知を出すか」だけ。自力では抜けられない止まり方（質問・承認待ち・
---エラー）の通知は `queue_if_busy` の本文と同じく設定に依らず配られるので、無効な環境でも
---エッジは張っておく必要がある。配るかどうかの判断は `process_done` が持つ
---
---**エッジは木を下る向きにしか張らない。** 報告（`## Report`）で張ると、オーケストレーターが
---ターンを終えるたびにワーカーが「送った相手が報告せずに止まった」で起こされる。判定を
---`on_sent` ではなくここに置くのは、`edges` を書くのがこの関数だけだから — 直接の呼び出し元
---（`rpc/handlers/chat.lua`）も同じ保証の下に入る。理由と代償は
---handbook/architecture/orchestration.md
---@param from_bufnr number 送信元（通知を受け取る側）
---@param to_bufnr number 送信先（完了を監視される側）
---@param kind "Request"|"Report"|nil この送信の向き（`orchestration_link.direction` の値）。
---  渡さなければ向き不明として張る = 従来どおり
---@return boolean subscribed ペアの往復上限・全体予算などで張らなかった場合 false
function M.subscribe(from_bufnr, to_bufnr, kind)
  local cfg = settings()

  if type(from_bufnr) ~= "number" or type(to_bufnr) ~= "number" or from_bufnr == to_bufnr then
    return false
  end
  if kind == "Report" then
    return false
  end
  if not (vim.api.nvim_buf_is_valid(from_bufnr) and vim.api.nvim_buf_is_valid(to_bufnr)) then
    return false
  end

  -- 同じ (A, B) への複数送信は1本に畳む。A が B に3回送っても通知は1回。
  -- この判定を上限より**前**に置く: 既に張ってあるエッジは生きていて通知も届くのに、
  -- 上限に当たったという理由で「購読しなかった」と警告するのは事実に反する。
  -- 同じワーカーに複数回ブリーフを送るのは `vibing-orchestrate` の通常の手順
  if edges[to_bufnr] and edges[to_bufnr][from_bufnr] then
    return true
  end

  -- 黙って張らないと、通知が来ない理由がどこにも残らない。A→B→A→B の往復自体は正当な
  -- ユースケース（Bの質問にAが答える）なので、循環検出ではなく回数で止めている
  local trips = trips_between(from_bufnr, to_bufnr)
  local max_round_trips = cfg.max_round_trips or DEFAULT_MAX_ROUND_TRIPS
  if trips >= max_round_trips then
    notify.warn(
      string.format(
        "Chats %d and %d have gone back and forth %d times without a manual send; not subscribing. "
          .. "Send a message in either chat yourself to reset the pair.",
        from_bufnr,
        to_bufnr,
        trips
      ),
      "Chat Notifications"
    )
    return false
  end

  -- ペアカウンタが苦手な形に効く最終防壁。苦手なのは配達が多くのペアに散る形で、毎回違う相手に
  -- 配り続ける扇（どのペアも1のまま）と、長い循環（A→B→C→A は1周でどのペアも1しか進まない）。
  -- どちらが先に当たるかは形と設定値次第で、既定では3チャットの循環はペア上限が先に拾う
  -- （8周＝24配達で、予算は50に届かない）
  --
  -- **両方の上限は購読の時点でしか見ない。** 既に張られたエッジは、その配達までに他のエッジが
  -- 予算を使い切っても配られるので、上限は「その時点で生きているエッジの数」ぶんだけ超過しうる。
  -- 配達直前に見る設計にはしていない: 認可済みの通知を配達時に落とすと、オーケストレータは
  -- ワーカーの完了を黙って取りこぼす。それはこのモジュールが避けるために存在している失敗そのもので、
  -- 一度きり・有界の超過より悪い。超過しても以降の `subscribe` は拒否されるので連鎖は止まる
  local max_wakes = cfg.max_wakes or DEFAULT_MAX_WAKES
  if wakes >= max_wakes then
    notify.warn(
      string.format(
        "Chat notifications have woken chats %d times without a manual send; "
          .. "not subscribing chat %d to chat %d. Send a message in any chat yourself to reset the budget.",
        wakes,
        from_bufnr,
        to_bufnr
      ),
      "Chat Notifications"
    )
    return false
  end

  edges[to_bufnr] = edges[to_bufnr] or {}
  edges[to_bufnr][from_bufnr] = true

  return true
end

---`from_bufnr` が `to_bufnr` に送った（即配達でもキュー投入でも）ことを記録する
---
---1つの出来事に対して2つの向きの後始末が要るので、呼び出し元に両方を覚えさせない。
---
---- **購読**: 「to が止まったら from に知らせる」を張る（送ったこと自体が購読の登録）
---- **watchdog の退役**: 「from が止まったら to に知らせる」を落とす。from 自身が口を開いた
---  以上それは同じ用件の二度目で、残すと to は同じことで二度起こされる。`to → from` の送信が
---  あればそこで張り直される
---
---向きが逆なことに注意: 張るのは `edges[to][from]`、抑止するのは `edges[from][to]`
---
---**抑止マークは向きに依らない（報告でも途中経過でも「自分から口を開いた」は同じ）が、購読は
---向きに依る。** 報告で張らないのは `subscribe` の役目で、判定に使う向きは呼び出し元が
---既に持っていれば渡す — `direction` は `git rev-parse` と frontmatter パースを伴うので、
---同じ送信について2度3度聞かない。渡されなければここで1度だけ聞く
---@param from_bufnr number
---@param to_bufnr number
---@param kind "Request"|"Report"|nil `orchestration_link.direction` の値（判っていれば）
function M.on_sent(from_bufnr, to_bufnr, kind)
  if type(from_bufnr) ~= "number" or type(to_bufnr) ~= "number" then
    return
  end

  M.subscribe(
    from_bufnr,
    to_bufnr,
    kind or require("vibing.application.chat.orchestration_link").direction(from_bufnr, to_bufnr)
  )

  -- **エッジそのものは消さない。** 消すと、from が「作業中の途中経過」を送っただけの場合にも
  -- 購読が永久に失われる。ツリー状のチャット網ではそれが常態で、中間ノードは子を待つ間に
  -- 一度停止し、子の報告で再稼働してから本命の報告を書く（#638）。送信の時点では、その
  -- メッセージが最終報告なのか途中経過なのかは機構には分からない。
  -- 代わりに「次の停止1回ぶんだけ黙らせる」印を置き、再稼働したらその印を捨てる
  reported[from_bufnr] = reported[from_bufnr] or {}
  reported[from_bufnr][to_bufnr] = true

  MessageQueue.drop_notification(to_bufnr, from_bufnr)
end

---@param bufnr number
---@param from_bufnr number
---@return boolean
function M.will_notify(bufnr, from_bufnr)
  local subscribed = edges[bufnr] ~= nil and edges[bufnr][from_bufnr] == true
  return subscribed and (settings().enabled or stop_reason_of(bufnr) ~= nil)
end

---発火判定の本体。分岐は `M.on_response_done` に書いてある
---@param bufnr number
local function process_done(bufnr)
  -- 自分宛キューの drain が先で、しかも設定に関わらず行う。`queue_if_busy` で積まれた本文は
  -- watchdog 通知を切っている環境でも届かなければならない。
  --
  -- 配達できた = bufnr はこのターンでは終わっておらず、続きのターンが控えているということなので、
  -- この完了は購読者に見せない。順序を逆にしても防げない理由と、この規則が拾えない側の順序は
  -- handbook/architecture/orchestration.md（#638）
  local restarted, held = drain(bufnr)
  if restarted then
    -- edges[bufnr] は消費せずに残す。bufnr が本当に止まったときの完了で配達される。
    -- 再稼働した以上、直前に送ったものは最終報告ではなかったので、抑止の印も捨てる
    reported[bufnr] = nil
    return
  end

  -- 停止理由は1回だけ読んで、以降の判断すべてに使う。この関数の中で理由が書き換わることは
  -- ないので、2度読んで食い違う心配はない
  local stop_reason = stop_reason_of(bufnr)

  -- 分岐2。まだ待ち合わせ中で、この完了は中間停止でしかない。理由は3つあるが帰結は同じなので
  -- 1つの述語にまとめてある:
  --
  -- - 並列度上限で配達を見送った（`held`）— このチャットはまだ用件を抱えていて、枠が空いた
  --   完了イベントで配り直され、そのとき再稼働する
  -- - 自分が送った相手がまだ完了を返していない（`is_waiting_on_others`）— エッジテーブルは
  --   親子を区別しないので、判定の意味は「誰かの返事を待っている」
  -- - 使用量リミットで止まり、リセット後に自分で再開する（`is_parked_on_limit`）
  --
  -- 例外も共通で、自力では抜けられない止まり方をしていたら保留しない。承認待ちも質問も未送信の
  -- `## User` セクションとして残るので、枠が空いて配り直しても `flush` は「下書きあり」として
  -- 断る。そのチャットは二度と走らず完了イベントも二度と来ないので、ここで保留すると親は
  -- 詰まったことを永久に知らない。
  --
  -- 抑止マーク（`reported`）はここでは**使い切らない**。マークが黙らせるのは停止そのものでは
  -- なく watchdog の配達1回ぶんで、保留した停止は誰にも配達していない。ここで捨てると、
  -- 本当に止まったときの配達で「もう自分から報告した相手」を二度起こすことになる
  if not stop_reason and (held or is_waiting_on_others(bufnr) or is_parked_on_limit(bufnr)) then
    return
  end

  -- 抑止マークの消費は配達判定より**前**。マークは「次の停止1回ぶん」の一時状態なので、
  -- 配達を見送るときも一緒に使い切らないと、見送っていた間のマークが残り、あとで張り直された
  -- 正当なエッジを黙って落とす
  local suppressed = reported[bufnr] or {}
  reported[bufnr] = nil

  local subscribers = edges[bufnr]
  if not subscribers then
    return
  end

  -- 配達した時点で購読は消える（one-shot）。B が次に完了しても、A が改めて送っていなければ
  -- 通知は飛ばない。自分から報告済みの相手も、購読は同じように使い切る — 用件は届いている。
  -- 配らない場合も消費するのは、one-shot の意味を「配達したら」ではなく「本当に止まったら」に
  -- 揃えるため。設定の on/off でエッジの寿命が変わると、有効にした瞬間に古い購読が一斉に
  -- 発火することになる
  edges[bufnr] = nil

  -- **`enabled` が決めるのは watchdog だけ。** 質問・承認待ち・エラーで止まったチャットは
  -- 自分では報告できず（`stop_reason_of` を参照）、外から誰かが動かさないかぎり二度と走らない。
  -- そこへの唯一の経路をオプトインの裏に置くと、既定の設定ではツリーが黙って止まる。
  -- `queue_if_busy` の本文と drain を `enabled` で塞がないのと同じ理由
  if not (settings().enabled or stop_reason) then
    return
  end

  for from_bufnr in pairs(subscribers) do
    -- 抑止マークは「同じ用件を自分から報告済み」を意味するが、その報告のあとで承認待ちや
    -- エラーに落ちたのなら、それは報告に載っていない新しい事実。分岐2が同じ例外を持つのと
    -- 揃える
    if (stop_reason or not suppressed[from_bufnr]) and vim.api.nvim_buf_is_valid(from_bufnr) then
      MessageQueue.enqueue_notification(from_bufnr, bufnr, stop_reason)
    end
  end
  for from_bufnr in pairs(subscribers) do
    drain(from_bufnr)
  end
end

---承認待ちの通知をまとめる窓、ミリ秒。
---
---実測: claude は1ターンで3本の PreToolUse フックを**0.54秒差で並列に**立ち上げる
---（`tests/perf/hook_concurrency.sh`）。1件ごとに配ると、オーケストレーターは同じ事実で
---3回起こされ、3ターンぶんのトークンを使う。窓はその束を1回の起床に畳むためだけにある。
---
---最初の1件が来た時点から固定で測る（到着ごとに延長しない）。延長式にすると、承認が切れ目なく
---続くあいだ通知が永遠に遅れる — まさに知らせたい状態で黙ることになる
local APPROVAL_NOTICE_WINDOW_MS = 1500

---承認待ち通知の合流状態。`[bufnr] = { seen = {request_id=true}, announced = n, timer = id }`
---@type table<number, {seen: table<string, boolean>, announced: number, timer: number?}>
local approval_notices = {}

---@param notice table
---@return number
local function seen_count(notice)
  return vim.tbl_count(notice.seen)
end

---frontmatter の `orchestrated_by` が指す、いま開いているチャット
---
---`edges` は one-shot で、最初の本当の停止で消える。そのあとユーザーが直接動かしたワーカーや
---auto-resume が再開したワーカーは、購読者のいないターンを走らせ、そこで出た承認待ちの
---届け先が無くなる。記録として残るのはこちら（`auto_resume.announce_gave_up` も同じ理由で
---これに頼る）。開かれていない親は bufnr を持たないので落とす — ここで背景に開くと、
---通知のために無関係なバッファを生やすことになる
---@param bufnr number
---@return number[]
local function recorded_orchestrators(bufnr)
  local chat_buf = require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
  if not chat_buf then
    return {}
  end

  local parents = {}
  local entries = require("vibing.application.chat.chat_locator").resolve_all(
    chat_buf:get_frontmatter_list("orchestrated_by")
  )
  for _, entry in ipairs(entries) do
    if entry.bufnr and entry.bufnr ~= bufnr then
      table.insert(parents, entry.bufnr)
    end
  end
  return parents
end

---購読者に「このチャットは承認待ちで止まっている」を配る。**それ以外は何もしない**
---
---`process_done` の兄弟であって一部ではない。あちらの3分岐はどれも「ターンが終わった」に
---属していて、承認待ちは**ターンが終わっていない**:
---
---- **自分宛キューの drain をしない。** 排出は `send_message()` を呼び、その冒頭は
---  `cancel_request()` — つまり待たせている当のターンを殺す
---- **並列度の枠を空けない。** プロセスは生きていて枠を占有し続けている
---- **エッジを消費しない。** ここで使い切ると、そのあとターンが本当に終わったときに配達先が
---  残らず、オーケストレーターは「承認が要る」だけ受け取って**完了報告を永久に受け取らない**。
---  これは中間通知であって停止の報告ではない
---
---`chat_notifications.enabled` は見ない。承認待ちも質問待ちも「自力では抜けられない止まり方」で、
---そちらは設定に依らず配るのがこのモジュールの規約
---@param bufnr number 答えを待って止まっているチャット
---@param status "waiting_approval"|"asked_question" `chat_status` と同じ語彙
local function deliver_stop_notice(bufnr, status)
  local recipients = vim.deepcopy(edges[bufnr] or {})
  for _, parent in ipairs(recorded_orchestrators(bufnr)) do
    recipients[parent] = true
  end

  for from_bufnr in pairs(recipients) do
    if vim.api.nvim_buf_is_valid(from_bufnr) then
      -- 語彙は `chat_status` と同じ文字列そのもの。`delivery_message` は
      -- `waiting_approval` を突き合わせて「代理で答えられるか」の案内を出し分けるので、
      -- 件数を接尾辞に付けるような変形はそこを黙って外す
      MessageQueue.enqueue_notification(from_bufnr, bufnr, status)
    end
  end
  for from_bufnr in pairs(recipients) do
    drain(from_bufnr)
  end
end

---このチャットのフックが1本、承認待ちでブロックに入った
---
---ターン終了イベント（`VibingResponseDone`）は飛ばない — 承認を kill せずに答えられるように
---なった以上、プロンプトが出てもターンは続いているからで、それが通知経路をそのまま塞いでいた。
---`chat_status` を直しても届くのはポーリングにだけで、push は別に口が要る。
---
---`request_id` で冪等。同じフックについて二度呼んでも配達は増えない。**期限切れのあとに次の
---承認が開いたら別のイベント**なので、そちらは新しい id として改めて配る
---@param bufnr number
---@param request_id string
function M.on_approval_waiting(bufnr, request_id)
  if type(bufnr) ~= "number" or type(request_id) ~= "string" or request_id == "" then
    return
  end

  local notice = approval_notices[bufnr] or { seen = {}, announced = 0 }
  approval_notices[bufnr] = notice
  if notice.seen[request_id] then
    return
  end
  notice.seen[request_id] = true

  -- 窓が開いていれば合流させるだけ。閉じるときに「前回知らせた数より増えているか」で
  -- 送るかどうかを決めるので、2件目以降のためにタイマーを張り直す必要がない
  if notice.timer then
    return
  end

  notice.timer = vim.fn.timer_start(APPROVAL_NOTICE_WINDOW_MS, function()
    M._flush_approval_notice(bufnr)
  end)
end

---合流窓を閉じる。テストが時間を待たずに呼べるよう、タイマーの中身を関数にしてある
---@param bufnr number
---@return boolean delivered
function M._flush_approval_notice(bufnr)
  local notice = approval_notices[bufnr]
  if not notice then
    return false
  end
  notice.timer = nil

  local count = seen_count(notice)
  if count <= notice.announced then
    return false
  end
  notice.announced = count

  deliver_stop_notice(bufnr, "waiting_approval")
  return true
end

---このチャットについての合流状態を捨てる
---
---承認が全部片付いた時点で呼ぶ。捨てないと、次に同じチャットが承認待ちになったとき
---`announced` が残っていて「増えていない」と判定され、**通知が飛ばない**
---@param bufnr number
function M.forget_approval_notices(bufnr)
  local notice = approval_notices[bufnr]
  if not notice then
    return
  end
  if notice.timer then
    pcall(vim.fn.timer_stop, notice.timer)
  end
  approval_notices[bufnr] = nil
end

---応答完了。自分宛キューの drain と、購読者への配達を行う
---
---発火判定は3分岐（#639 / #640）:
---  1. 自分宛キューを流せた → この tick で自分が再稼働する → 配達もエッジ消費もしない
---  2. 並列度上限で配達を見送った、自分が張った未消費のエッジが残っている、または使用量
---     リミットで駐車中 → まだ待ち合わせ中の停止 → 親への配達を保留
---  3. どちらでもない → 本当に止まった → 購読者へ配達
---2 の例外は `stop_reason_of` が非nilのとき（自力では抜けられない止まり方）で、上限による
---保留にも同じ例外がかかる。3 で `chat_notifications.enabled` を見るのも同じ例外つきで、
---無効でもその止まり方だけは配る
---
---そのあとに `retry_held`。このターンが終わったことで並列度の枠が1つ空いたので、上限で
---見送られていた配達をここで拾う。順序が逆だと、空いた枠を他所に先に取られる
---@param bufnr number
function M.on_response_done(bufnr)
  process_done(bufnr)
  retry_held(bufnr)
end

---人間が手動送信した。上限カウンタにとってはこれが起点になる
---
---`on_response_done` と対になるイベント入口で、名前もそちらに合わせてある。「bufnr の状態を
---消す」関数ではなく「人間が動いた、その帰結をモジュールが決める」関数なので、bufnr を取りつつ
---全体予算まで触るのが正しい形になる。
---
---ペアは bufnr が関わるものを全て落とす。人間が A に介入した以上、A を通る連鎖はもう無人では
---ない。全体予算は「無人で走り続けている」ことへの防壁なので、その前提が切れたら残す意味がない。
---
---代償として、全体予算は1本しかないので無関係な2つのオーケストレーションが同じ予算を分け合う:
---一方が使い切れば他方も止まり、一方への `<CR>` が他方の予算も戻す。連結成分ごとに持つ設計は
---`subscribe` の時点で成分が決まらない（新しい相手への扇はどのペアにも属さない）ため採らない
---@param bufnr number
function M.on_manual_send(bufnr)
  drop_pairs_of(bufnr)
  wakes = 0
end

---バッファが消えたので関連する購読・キューを捨てる
---@param bufnr number
function M.forget(bufnr)
  MessageQueue.forget(bufnr)

  -- 早期returnより前。合流窓には**タイマーが張ってある**ことがあり、そこだけは空振りではない:
  -- 消えたバッファについて後から発火すると、誰も読まないバッファへの配達を起こす
  M.forget_approval_notices(bufnr)

  -- autocmdはパターン無しで登録しているので、エディタ内のどのバッファを閉じても走る。
  -- 既定（無効）では状態が空のまま、全テーブルの走査だけが通常の編集操作ごとに起きる。
  -- キューは自分の空振りを自分で弾くので、ここで見るのは自分の状態だけ
  if not (next(edges) or next(round_trips) or next(reported) or next(held_by_limit)) then
    return
  end

  edges[bufnr] = nil
  reported[bufnr] = nil
  held_by_limit[bufnr] = nil
  drop_pairs_of(bufnr)

  -- 空になった内側のテーブルはキーごと消す。残すと `next(edges)` / `next(reported)` が真のまま
  -- 0件を抱えることになり、上の早期returnが以降ずっと素通りしなくなる。この関数はパターン無しの
  -- `BufDelete` から走るので、それは通常の編集操作のたびに全走査が復活するということ
  for other, subscribers in pairs(edges) do
    subscribers[bufnr] = nil
    if next(subscribers) == nil then
      edges[other] = nil
    end
  end
  for other, targets in pairs(reported) do
    targets[bufnr] = nil
    if next(targets) == nil then
      reported[other] = nil
    end
  end
end

---autocmdを登録する
---
---`enabled` はここでは見ない。イベント自体は設定に関わらず発火するので、購読側でだけ判定して
---おけば、実行中に設定を変えた場合も追従する。無効時のコストは1ターンにつき空振り1回
function M.setup()
  local group = vim.api.nvim_create_augroup(AUGROUP, { clear = true })

  require("vibing.core.events").on_response_done(group, "completion notifier", M.on_response_done)

  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = group,
    callback = function(event)
      M.forget(event.buf)
    end,
  })
end

return M
