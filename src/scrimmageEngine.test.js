// @vitest-environment node
import { describe, it, expect } from 'vitest'
import { readFileSync } from 'node:fs'
import { buildEngine, enginePath } from '../scripts/build_scrimmage_engine.mjs'
import { generateScrimmageBoard } from './constants.js'

const input = {
  players: Array.from({ length: 12 }, (_, i) => ({ id: 'p' + i, name: 'Player ' + i, positions: ['P', 'C', '1B', '2B', '3B', 'SS', 'OF'], locks: {} })),
  rounds: 6, slots: ['P', 'C', '1B', '2B', '3B', 'SS', 'LF', 'CF', 'RF'], hittersPerRound: 'auto', catcherHold: 2, pitcherRoundsMax: 1, seed: 'same',
}

describe("the iPhone app's lineup code", () => {
  it('is up to date with the website (else run node scripts/build_scrimmage_engine.mjs)', async () => {
    expect(readFileSync(enginePath, 'utf8')).toBe(await buildEngine())
  })
  it('makes the same board as the website', () => {
    const engine = new Function(readFileSync(enginePath, 'utf8') + ';return ROPScrimmage')()
    expect(engine.generateScrimmageBoard(input)).toEqual(generateScrimmageBoard(input))
  })
})
