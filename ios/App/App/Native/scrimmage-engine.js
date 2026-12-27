// Made by scripts/build_scrimmage_engine.mjs from src/constants.js. Do not edit.
var ROPScrimmage = (() => {
  var __defProp = Object.defineProperty;
  var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
  var __getOwnPropNames = Object.getOwnPropertyNames;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __export = (target, all) => {
    for (var name in all)
      __defProp(target, name, { get: all[name], enumerable: true });
  };
  var __copyProps = (to, from, except, desc) => {
    if (from && typeof from === "object" || typeof from === "function") {
      for (let key of __getOwnPropNames(from))
        if (!__hasOwnProp.call(to, key) && key !== except)
          __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
    }
    return to;
  };
  var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);

  // <stdin>
  var stdin_exports = {};
  __export(stdin_exports, {
    generateScrimmageBoard: () => generateScrimmageBoard,
    repairScrimmageBoard: () => repairScrimmageBoard
  });

  // src/constants.js
  var PACE_ANCHOR_WINDOW_MS = 3 * 60 * 60 * 1e3;
  var ATTENDANCE_GRACE_MS = 60 * 1e3;
  var TWO_HOURS_MS = 2 * 60 * 60 * 1e3;
  var SCRIMMAGE_FIELD_SLOTS = ["P", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF"];
  var SCRIMMAGE_SLOT_KEEP_PRIORITY = ["P", "C", "SS", "2B", "3B", "1B", "LF", "CF", "RF"];
  var SCRIMMAGE_OF_SLOTS = ["LF", "CF", "RF"];
  function scrimmageHash(s) {
    let h = 2166136261 >>> 0;
    const str = String(s);
    for (let i = 0; i < str.length; i++) {
      h ^= str.charCodeAt(i);
      h = Math.imul(h, 16777619);
    }
    return h >>> 0;
  }
  function scrimmageRng(seed) {
    let a = scrimmageHash(seed);
    return function() {
      a |= 0;
      a = a + 1831565813 | 0;
      let t = Math.imul(a ^ a >>> 15, 1 | a);
      t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
      return ((t ^ t >>> 14) >>> 0) / 4294967296;
    };
  }
  function scrimmagePlayerById(players, id) {
    return players.find((p) => p.id === id) || null;
  }
  function scrimmageMatchAssign(playerList, slots) {
    const slotOf = {};
    const tryKuhn = (slotIdx, visited) => {
      for (let pi = 0; pi < playerList.length; pi++) {
        if (visited.has(pi)) continue;
        if (!scrimmageEligibleForSlot(playerList[pi], slots[slotIdx])) continue;
        visited.add(pi);
        if (slotOf[pi] === void 0 || tryKuhn(slotOf[pi], visited)) {
          slotOf[pi] = slotIdx;
          return true;
        }
      }
      return false;
    };
    for (let si = 0; si < slots.length; si++) tryKuhn(si, /* @__PURE__ */ new Set());
    const bySlot = {};
    Object.keys(slotOf).forEach((pi) => {
      bySlot[slotOf[pi]] = Number(pi);
    });
    return bySlot;
  }
  function scrimmageMaxMatch(playerList, slots) {
    return Object.keys(scrimmageMatchAssign(playerList, slots)).length;
  }
  function scrimmageEligibleForSlot(player, slot) {
    const locks = player && player.locks || {};
    if (locks.sitOut) return false;
    if (locks.position) return locks.position === slot;
    const pos = player && player.positions || [];
    if (slot === "P") return !locks.noPitch && pos.includes("P");
    if (slot === "C") return !locks.noCatch && pos.includes("C");
    if (pos.length === 0) return true;
    if (SCRIMMAGE_OF_SLOTS.includes(slot)) return pos.includes("OF") || pos.includes(slot);
    return pos.includes(slot) || pos.includes("IF");
  }
  function scrimmageHasRealPositions(p) {
    return !!(p.positions || []).length;
  }
  function resolveScrimmageHitters(hittersPerRound, playerCount, slotCount) {
    if (hittersPerRound == null || hittersPerRound === "auto") return Math.max(1, playerCount - slotCount);
    return Math.max(1, Math.round(hittersPerRound));
  }
  function scrimmageBuildBoard(cfg) {
    const { rounds, fieldSlots, players, catcherHold, pitcherRoundsMax, autoHitters, pinnedHitters, rand } = cfg;
    const hasP = fieldSlots.includes("P");
    const hasC = fieldSlots.includes("C");
    const board = [];
    const hitCount = {}, pitchCount = {}, catchCount = {}, slotCount = {}, lastHitRound = {};
    players.forEach((p) => {
      hitCount[p.id] = 0;
      pitchCount[p.id] = 0;
      catchCount[p.id] = 0;
      lastHitRound[p.id] = -99;
    });
    const eligPitchers = players.filter((p) => scrimmageEligibleForSlot(p, "P"));
    const eligCatchers = players.filter((p) => scrimmageEligibleForSlot(p, "C"));
    const pitcherCanExceed = hasP && eligPitchers.length > 0 && eligPitchers.length * pitcherRoundsMax < rounds;
    let activeCatcher = null;
    let prevRoundSlot = {};
    for (let r = 0; r < rounds; r++) {
      const round = { slots: {} };
      const used = /* @__PURE__ */ new Set();
      const thisRoundSlot = {};
      players.forEach((p) => {
        const lp = p.locks && p.locks.position;
        if (lp && fieldSlots.includes(lp) && !(lp in round.slots) && !used.has(p.id)) {
          round.slots[lp] = { player_id: p.id };
          used.add(p.id);
          thisRoundSlot[p.id] = lp;
          slotCount[p.id + "|" + lp] = (slotCount[p.id + "|" + lp] || 0) + 1;
        }
      });
      if (hasC && !("C" in round.slots)) {
        const holdOpen = activeCatcher && activeCatcher.roundsLeft > 0;
        const holdPlayer = holdOpen ? scrimmagePlayerById(players, activeCatcher.id) : null;
        if (holdOpen && holdPlayer && !used.has(holdPlayer.id) && scrimmageEligibleForSlot(holdPlayer, "C")) {
          round.slots.C = { player_id: holdPlayer.id };
          used.add(holdPlayer.id);
          thisRoundSlot[holdPlayer.id] = "C";
          catchCount[holdPlayer.id]++;
          activeCatcher.roundsLeft--;
        } else {
          const cands = eligCatchers.filter((p) => !used.has(p.id) && !(p.locks && p.locks.position));
          if (cands.length) {
            cands.sort((a, b) => catchCount[a.id] - catchCount[b.id] || rand() - 0.5);
            const chosen = cands[0];
            round.slots.C = { player_id: chosen.id };
            used.add(chosen.id);
            thisRoundSlot[chosen.id] = "C";
            catchCount[chosen.id]++;
            activeCatcher = { id: chosen.id, roundsLeft: catcherHold - 1 };
          } else {
            round.slots.C = null;
          }
        }
        if (activeCatcher && activeCatcher.roundsLeft <= 0) activeCatcher = null;
      }
      if (hasP && !("P" in round.slots)) {
        let cands = eligPitchers.filter((p) => !used.has(p.id) && !(p.locks && p.locks.position));
        const withinMax = cands.filter((p) => pitchCount[p.id] < pitcherRoundsMax);
        const pool = !pitcherCanExceed && withinMax.length ? withinMax : cands;
        if (pool.length) {
          pool.sort((a, b) => pitchCount[a.id] - pitchCount[b.id] || rand() - 0.5);
          const chosen = pool[0];
          round.slots.P = { player_id: chosen.id };
          used.add(chosen.id);
          thisRoundSlot[chosen.id] = "P";
          pitchCount[chosen.id]++;
        } else {
          round.slots.P = null;
        }
      }
      const openFieldSlots = fieldSlots.filter((s) => s !== "P" && s !== "C" && !(s in round.slots));
      const fieldPool = players.filter((p) => !used.has(p.id));
      const targetHitters = autoHitters ? Math.max(0, fieldPool.length - openFieldSlots.length) : Math.min(pinnedHitters, Math.max(0, fieldPool.length - openFieldSlots.length));
      const batOrder = fieldPool.slice().sort((a, b) => hitCount[a.id] - hitCount[b.id] || lastHitRound[a.id] - lastHitRound[b.id] || rand() - 0.5);
      const batters = [];
      const batterIds = /* @__PURE__ */ new Set();
      for (const p of batOrder) {
        if (batters.length >= targetHitters) break;
        if (p.locks && p.locks.noHit) continue;
        const remainingFielders = fieldPool.filter((x) => x.id !== p.id && !batterIds.has(x.id));
        const cover = scrimmageMaxMatch(remainingFielders, openFieldSlots);
        if (cover >= Math.min(openFieldSlots.length, remainingFielders.length)) {
          batters.push(p);
          batterIds.add(p.id);
        }
      }
      const fielders = fieldPool.filter((p) => !batterIds.has(p.id)).map((p) => [p, scrimmageFieldScore(p, "1B", slotCount, hitCount, prevRoundSlot, rand) + rand()]).sort((a, b) => a[1] - b[1]).map((x) => x[0]);
      const bySlot = scrimmageMatchAssign(fielders, openFieldSlots);
      openFieldSlots.forEach((s, k) => {
        const fi = bySlot[k];
        if (fi == null || fielders[fi] == null) {
          round.slots[s] = null;
          return;
        }
        const chosen = fielders[fi];
        round.slots[s] = { player_id: chosen.id };
        used.add(chosen.id);
        thisRoundSlot[chosen.id] = s;
        slotCount[chosen.id + "|" + s] = (slotCount[chosen.id + "|" + s] || 0) + 1;
      });
      const finalBatters = batters.slice();
      if (autoHitters) {
        fielders.forEach((p) => {
          if (!used.has(p.id) && !(p.locks && p.locks.noHit)) finalBatters.push(p);
        });
      }
      finalBatters.forEach((p, i) => {
        round.slots["H" + (i + 1)] = { player_id: p.id };
        hitCount[p.id]++;
        lastHitRound[p.id] = r;
        used.add(p.id);
        thisRoundSlot[p.id] = "H";
      });
      board.push(round);
      prevRoundSlot = thisRoundSlot;
    }
    return board;
  }
  function scrimmageFieldScore(p, slot, slotCount, hitCount, prevRoundSlot, rand) {
    const inSlot = slotCount[p.id + "|" + slot] || 0;
    const noPos = scrimmageHasRealPositions(p) ? 0 : 5;
    const sameAsLast = prevRoundSlot[p.id] === slot ? 2 : 0;
    const batBias = -(hitCount[p.id] || 0) * 2;
    return inSlot * 3 + noPos + sameAsLast + batBias + rand() * 0.5;
  }
  function scrimmageHitCounts(board, players) {
    const c = {};
    players.forEach((p) => c[p.id] = 0);
    board.forEach((rd) => Object.keys(rd.slots).forEach((s) => {
      if (/^H\d+$/.test(s)) {
        const a = rd.slots[s];
        if (a && a.player_id && a.player_id in c) c[a.player_id]++;
      }
    }));
    return c;
  }
  function scrimmageSlotCounts(board) {
    const c = {};
    board.forEach((rd) => Object.keys(rd.slots).forEach((s) => {
      if (/^H\d+$/.test(s)) return;
      const a = rd.slots[s];
      if (a && a.player_id) c[a.player_id + "|" + s] = (c[a.player_id + "|" + s] || 0) + 1;
    }));
    return c;
  }
  function scrimmageRoleCounts(board, slot) {
    const c = {};
    board.forEach((rd) => {
      const a = rd.slots[slot];
      if (a && a.player_id) c[a.player_id] = (c[a.player_id] || 0) + 1;
    });
    return c;
  }
  function scrimmageScoreBoard(board, players, fieldSlots, catcherHold, pitcherRoundsMax) {
    const hits = scrimmageHitCounts(board, players);
    const hv = players.map((p) => hits[p.id]);
    const hitSpread = hv.length ? Math.max(...hv) - Math.min(...hv) : 0;
    const pitchC = scrimmageRoleCountsSafe(board, "P");
    const nPitchers = Object.keys(pitchC).length || 1;
    const pitchAllowance = Math.max(pitcherRoundsMax, Math.ceil(board.length / nPitchers));
    let pitcherViolations = 0;
    Object.values(pitchC).forEach((n) => {
      if (n > pitchAllowance) pitcherViolations += n - pitchAllowance;
    });
    const catRounds = {};
    board.forEach((rd, ri) => {
      const a = rd.slots.C;
      if (a && a.player_id) (catRounds[a.player_id] || (catRounds[a.player_id] = [])).push(ri);
    });
    let catcherRunViolations = 0;
    Object.values(catRounds).forEach((list) => {
      list.sort((a, b) => a - b);
      let runStart = list[0], prev = list[0];
      for (let i = 1; i < list.length; i++) {
        if (list[i] === prev + 1) {
          prev = list[i];
          continue;
        }
        const len2 = prev - runStart + 1;
        if (len2 > catcherHold) catcherRunViolations += len2 - catcherHold;
        else if (len2 < catcherHold && prev < board.length - 1) catcherRunViolations += catcherHold - len2;
        runStart = list[i];
        prev = list[i];
      }
      const len = prev - runStart + 1;
      if (len > catcherHold) catcherRunViolations += len - catcherHold;
      else if (len < catcherHold && prev < board.length - 1) catcherRunViolations += catcherHold - len;
    });
    const slotC = scrimmageSlotCounts(board);
    let positionSpreadVariance = 0;
    players.forEach((p) => {
      const counts = fieldSlots.filter((s) => s !== "P" && s !== "C").map((s) => slotC[p.id + "|" + s] || 0).filter((n) => n > 0);
      if (counts.length < 2) return;
      const mean = counts.reduce((a, b) => a + b, 0) / counts.length;
      positionSpreadVariance += counts.reduce((a, b) => a + (b - mean) * (b - mean), 0) / counts.length;
    });
    return { hitSpread, pitcherViolations, catcherRunViolations, positionSpreadVariance };
  }
  function scrimmageRoleCountsSafe(board, slot) {
    return scrimmageRoleCounts(board, slot);
  }
  function scrimmageBetterScore(a, b) {
    if (a.hitSpread !== b.hitSpread) return a.hitSpread < b.hitSpread;
    if (a.pitcherViolations !== b.pitcherViolations) return a.pitcherViolations < b.pitcherViolations;
    if (a.catcherRunViolations !== b.catcherRunViolations) return a.catcherRunViolations < b.catcherRunViolations;
    return a.positionSpreadVariance < b.positionSpreadVariance;
  }
  function scrimmageWarnings(players, rounds, fieldSlots, catcherHold, pitcherRoundsMax, board, roundLabel) {
    const w = [];
    const unit = (roundLabel || "round").toLowerCase();
    const units = unit + "s";
    const hasP = fieldSlots.includes("P"), hasC = fieldSlots.includes("C");
    const eligP = players.filter((p) => scrimmageEligibleForSlot(p, "P"));
    const eligC = players.filter((p) => scrimmageEligibleForSlot(p, "C"));
    if (hasP && eligP.length === 0) {
      w.push("No players are set as pitchers. The pitcher spot stays Open every " + unit + ". Turn the pitcher off in Round rules for coach pitch, or set a pitcher on a player's profile.");
    } else if (hasP && eligP.length * pitcherRoundsMax < rounds) {
      w.push("Only " + eligP.length + " " + (eligP.length === 1 ? "pitcher" : "pitchers") + " for " + rounds + " " + units + ". Some will pitch more than once.");
    }
    if (hasC && eligC.length === 0) {
      w.push("No players are set as catchers. The catcher spot stays Open every " + unit + ". Turn the catcher off in Round rules, or set a catcher on a player's profile.");
    } else if (hasC) {
      const turns = Math.ceil(rounds / catcherHold);
      if (eligC.length < turns) w.push("Only " + eligC.length + " " + (eligC.length === 1 ? "catcher" : "catchers") + " for " + turns + " catching turns. Some will catch more than once.");
    }
    fieldSlots.forEach((s) => {
      if (s === "P" || s === "C") return;
      if (!players.some((p) => scrimmageEligibleForSlot(p, s))) w.push("No players are eligible for " + s + ". It stays Open. Turn " + s + " off in Round rules, or fill it with a coach or helper.");
    });
    if (board) {
      const openEligibleSlots = fieldSlots.filter((s) => s !== "P" && s !== "C" && players.some((p) => scrimmageEligibleForSlot(p, s)));
      let openCount = 0;
      board.forEach((rd) => {
        openEligibleSlots.forEach((s) => {
          if (!rd.slots[s]) openCount++;
        });
      });
      if (openCount > 0) {
        w.push(openCount + " field " + (openCount === 1 ? "slot stayed" : "slots stayed") + " Open even though players are eligible -- usually too many " + units + " need the same few eligible players at once. Add " + units + ", have more players cover that position on the roster, or turn the slot off in Round rules.");
      }
    }
    const noPos = players.filter((p) => !scrimmageHasRealPositions(p) && !(p.locks && p.locks.sitOut));
    if (noPos.length) w.push(noPos.length + " " + (noPos.length === 1 ? "player has" : "players have") + " no positions set. They'll be placed anywhere except pitcher and catcher.");
    players.forEach((p) => {
      const lp = p.locks && p.locks.position;
      if (lp && !fieldSlots.includes(lp)) w.push((p.name || "A player") + " is locked to " + lp + ", which is turned off. They will only bat.");
    });
    if (board) {
      const hits = scrimmageHitCounts(board, players);
      const present = players.filter((p) => !(p.locks && p.locks.sitOut));
      const hv = present.map((p) => hits[p.id]);
      if (hv.length) {
        const spread = Math.max(...hv) - Math.min(...hv);
        if (spread > 1) {
          const min = Math.min(...hv);
          const low = present.filter((p) => hits[p.id] === min).map((p) => p.name || p.id);
          w.push("Batting is uneven: " + low.join(", ") + " " + (low.length === 1 ? "bats" : "bat") + " " + min + " " + (min === 1 ? "time" : "times") + " while others bat " + Math.max(...hv) + ".");
        }
      }
    }
    return w;
  }
  function generateScrimmageBoard(input) {
    const rounds = Math.max(1, Math.round(input.rounds || 1));
    const fieldSlots = input.slots && input.slots.length ? input.slots.slice() : [...SCRIMMAGE_FIELD_SLOTS];
    const players = (input.players || []).filter((p) => !(p.locks && p.locks.sitOut));
    const catcherHold = Math.max(1, Math.min(input.catcherHold || 2, rounds));
    const pitcherRoundsMax = Math.max(1, input.pitcherRoundsMax || 1);
    const autoHitters = input.hittersPerRound == null || input.hittersPerRound === "auto";
    const pinnedHitters = autoHitters ? 0 : resolveScrimmageHitters(input.hittersPerRound, players.length, fieldSlots.length);
    const seed = input.seed || "scrimmage";
    if (!players.length) {
      return { board: Array.from({ length: rounds }, () => ({ slots: {} })), warnings: ["No players available. Take attendance or add players to the roster."] };
    }
    let best = null;
    const RETRIES = 30;
    for (let attempt = 0; attempt < RETRIES; attempt++) {
      const rand = scrimmageRng(seed + "::" + attempt);
      const board = scrimmageBuildBoard({ rounds, fieldSlots, players, catcherHold, pitcherRoundsMax, autoHitters, pinnedHitters, rand });
      const score = scrimmageScoreBoard(board, players, fieldSlots, catcherHold, pitcherRoundsMax);
      if (!best || scrimmageBetterScore(score, best.score)) best = { board, score };
    }
    if (best.score.hitSpread > 1) {
      const hc = scrimmageHitCounts(best.board, players);
      const lockedPos = {};
      players.forEach((p) => {
        if (p.locks && p.locks.position) lockedPos[p.id] = p.locks.position;
      });
      scrimmageRebalanceHits(best.board, players, fieldSlots, hc, lockedPos, scrimmageRng(seed + "::rebalance"));
      best.board.forEach(scrimmageCompactHitters);
    }
    const warnings = scrimmageWarnings(input.players || [], rounds, fieldSlots, catcherHold, pitcherRoundsMax, best.board, input.roundLabel);
    return { board: best.board, warnings };
  }
  function repairScrimmageBoard(input, existingBoard) {
    const fieldSlots = input.slots && input.slots.length ? input.slots.slice() : [...SCRIMMAGE_FIELD_SLOTS];
    const players = (input.players || []).filter((p) => !(p.locks && p.locks.sitOut));
    const catcherHold = Math.max(1, Math.min(input.catcherHold || 2, Math.max(1, (existingBoard || []).length)));
    const pitcherRoundsMax = Math.max(1, input.pitcherRoundsMax || 1);
    const autoHitters = input.hittersPerRound == null || input.hittersPerRound === "auto";
    const pinnedHitters = autoHitters ? 0 : resolveScrimmageHitters(input.hittersPerRound, players.length, fieldSlots.length);
    const seed = (input.seed || "scrimmage") + "::repair";
    const rand = scrimmageRng(seed);
    const presentIds = new Set(players.map((p) => p.id));
    const lockedPos = {};
    players.forEach((p) => {
      if (p.locks && p.locks.position) lockedPos[p.id] = p.locks.position;
    });
    const board = (existingBoard || []).map((rd) => ({ slots: Object.assign({}, rd.slots) }));
    const rounds = board.length;
    board.forEach((rd) => {
      Object.keys(rd.slots).forEach((s) => {
        const a = rd.slots[s];
        if (a && a.player_id && !presentIds.has(a.player_id)) rd.slots[s] = /^H\d+$/.test(s) ? void 0 : null;
      });
      scrimmageCompactHitters(rd);
    });
    const hitCount = scrimmageHitCounts(board, players);
    const slotCount = scrimmageSlotCounts(board);
    const pitchCount = scrimmageRoleCounts(board, "P");
    const catchCount = scrimmageRoleCounts(board, "C");
    players.forEach((p) => {
      if (!(p.id in hitCount)) hitCount[p.id] = 0;
      if (!(p.id in pitchCount)) pitchCount[p.id] = 0;
      if (!(p.id in catchCount)) catchCount[p.id] = 0;
    });
    const usedInRound = (ri) => {
      const set = /* @__PURE__ */ new Set();
      Object.keys(board[ri].slots).forEach((s) => {
        const a = board[ri].slots[s];
        if (a && a.player_id) set.add(a.player_id);
      });
      return set;
    };
    const battersInRound = (ri) => Object.keys(board[ri].slots).filter((s) => /^H\d+$/.test(s)).map((s) => board[ri].slots[s]).filter((a) => a && a.player_id).map((a) => a.player_id);
    for (let ri = 0; ri < rounds; ri++) {
      const emptyFieldSlots = fieldSlots.filter((s) => s in board[ri].slots && board[ri].slots[s] === null);
      fieldSlots.forEach((s) => {
        if (!(s in board[ri].slots)) emptyFieldSlots.push(s);
      });
      emptyFieldSlots.sort((a, b) => SCRIMMAGE_SLOT_KEEP_PRIORITY.indexOf(a) - SCRIMMAGE_SLOT_KEEP_PRIORITY.indexOf(b));
      for (const s of emptyFieldSlots) {
        const fielding = new Set(Object.keys(board[ri].slots).filter((k) => !/^H\d+$/.test(k)).map((k) => board[ri].slots[k]).filter((a) => a && a.player_id).map((a) => a.player_id));
        const batters = battersInRound(ri);
        let cands = players.filter((p) => !fielding.has(p.id) && scrimmageEligibleForSlot(p, s) && (!lockedPos[p.id] || lockedPos[p.id] === s));
        if (!cands.length) {
          board[ri].slots[s] = null;
          continue;
        }
        cands.sort((a, b) => {
          const ab = batters.includes(a.id) ? 0 : 1, bb = batters.includes(b.id) ? 0 : 1;
          if (ab !== bb) return ab - bb;
          return scrimmageFieldScore(a, s, slotCount, hitCount, {}, rand) - scrimmageFieldScore(b, s, slotCount, hitCount, {}, rand);
        });
        const chosen = cands[0];
        const hs = Object.keys(board[ri].slots).find((k) => /^H\d+$/.test(k) && board[ri].slots[k] && board[ri].slots[k].player_id === chosen.id);
        if (hs) {
          board[ri].slots[hs] = void 0;
          hitCount[chosen.id] = Math.max(0, (hitCount[chosen.id] || 0) - 1);
        }
        board[ri].slots[s] = { player_id: chosen.id };
        if (s === "P") pitchCount[chosen.id] = (pitchCount[chosen.id] || 0) + 1;
        else if (s === "C") catchCount[chosen.id] = (catchCount[chosen.id] || 0) + 1;
        else slotCount[chosen.id + "|" + s] = (slotCount[chosen.id + "|" + s] || 0) + 1;
        scrimmageCompactHitters(board[ri]);
      }
    }
    const present = players.filter((p) => !(p.locks && (p.locks.sitOut || p.locks.noHit)));
    const totalHit = {};
    present.forEach((p) => {
      totalHit[p.id] = 0;
    });
    for (let ri = 0; ri < rounds; ri++) {
      const rd = board[ri].slots;
      Object.keys(rd).filter((k) => /^H\d+$/.test(k)).forEach((k) => {
        delete rd[k];
      });
      const fieldingHere = new Set(Object.keys(rd).map((k) => rd[k]).filter((a) => a && a.player_id).map((a) => a.player_id));
      let batters = present.filter((p) => !fieldingHere.has(p.id));
      batters.sort((a, b) => totalHit[a.id] - totalHit[b.id] || rand() - 0.5);
      if (!autoHitters) batters = batters.slice(0, Math.max(0, pinnedHitters));
      batters.forEach((p, i) => {
        rd["H" + (i + 1)] = { player_id: p.id };
        totalHit[p.id]++;
      });
    }
    board.forEach(scrimmageCompactHitters);
    const lockedRepair = {};
    present.forEach((p) => {
      if (p.locks && p.locks.position) lockedRepair[p.id] = p.locks.position;
    });
    for (let guard = 0; guard < 60; guard++) {
      const hc = scrimmageHitCounts(board, present);
      const hv = present.map((p) => hc[p.id] || 0);
      if (!hv.length) break;
      const hi = Math.max(...hv), lo = Math.min(...hv);
      if (hi - lo <= 1) break;
      const over = present.filter((p) => (hc[p.id] || 0) === hi && !lockedRepair[p.id] && !(p.locks && p.locks.noHit));
      const under = present.filter((p) => (hc[p.id] || 0) === lo && !lockedRepair[p.id]);
      let did = false;
      for (const o of over) {
        for (let ri = 0; ri < rounds && !did; ri++) {
          const rd = board[ri].slots;
          const oHit = Object.keys(rd).find((k) => /^H\d+$/.test(k) && rd[k] && rd[k].player_id === o.id);
          if (!oHit) continue;
          for (const u of under) {
            const uSlot = Object.keys(rd).find((k) => !/^H\d+$/.test(k) && k !== "C" && k !== "P" && rd[k] && rd[k].player_id === u.id);
            if (!uSlot) continue;
            if (!scrimmageEligibleForSlot(o, uSlot)) continue;
            rd[uSlot] = { player_id: o.id };
            rd[oHit] = { player_id: u.id };
            did = true;
            break;
          }
        }
        if (did) break;
      }
      if (!did) break;
    }
    board.forEach(scrimmageCompactHitters);
    const warnings = scrimmageWarnings(input.players || [], rounds, fieldSlots, catcherHold, pitcherRoundsMax, board, input.roundLabel);
    return { board, warnings };
  }
  function scrimmageCompactHitters(round) {
    const hs = Object.keys(round.slots).filter((k) => /^H\d+$/.test(k)).sort((a, b) => parseInt(a.slice(1)) - parseInt(b.slice(1)));
    const kept = hs.map((k) => round.slots[k]).filter((a) => a && a.player_id);
    hs.forEach((k) => {
      delete round.slots[k];
    });
    kept.forEach((a, i) => {
      round.slots["H" + (i + 1)] = a;
    });
  }
  function scrimmageRebalanceHits(board, players, fieldSlots, hitCount, lockedPos, rand) {
    const byId = Object.fromEntries(players.map((p) => [p.id, p]));
    const nonHitField = ["1B", "2B", "3B", "SS", "LF", "CF", "RF"];
    for (let guard = 0; guard < 120; guard++) {
      const present = players.filter((p) => !(p.locks && (p.locks.sitOut || p.locks.noHit)));
      const hv = present.map((p) => hitCount[p.id] || 0);
      if (!hv.length) return;
      const hi = Math.max(...hv), lo = Math.min(...hv);
      if (hi - lo <= 1) return;
      const over = present.filter((p) => (hitCount[p.id] || 0) === hi && !lockedPos[p.id]);
      const under = present.filter((p) => (hitCount[p.id] || 0) === lo && !lockedPos[p.id]);
      let done = false;
      for (const u of under) {
        for (let ri = 0; ri < board.length && !done; ri++) {
          const rd = board[ri].slots;
          const uSlot = nonHitField.find((s) => rd[s] && rd[s].player_id === u.id);
          if (!uSlot) continue;
          for (const o of over) {
            const oHits = Object.keys(rd).find((k) => /^H\d+$/.test(k) && rd[k] && rd[k].player_id === o.id);
            if (!oHits) continue;
            const rSlots = nonHitField.filter((s) => rd[s] && rd[s].player_id);
            const otherFielders = rSlots.map((s) => byId[rd[s].player_id]).filter((p) => p && p.id !== u.id && !lockedPos[p.id]);
            if (otherFielders.length !== rSlots.length - 1) continue;
            const cand = [o, ...otherFielders];
            const bySlot = scrimmageMatchAssign(cand, rSlots);
            if (Object.keys(bySlot).length !== rSlots.length) continue;
            rSlots.forEach((s, si) => {
              const ci = bySlot[si];
              if (ci != null) rd[s] = { player_id: cand[ci].id };
            });
            rd[oHits] = { player_id: u.id };
            hitCount[o.id]--;
            hitCount[u.id]++;
            done = true;
            break;
          }
        }
        if (done) break;
      }
      if (!done) return;
    }
  }
  return __toCommonJS(stdin_exports);
})();
