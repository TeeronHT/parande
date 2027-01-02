import type { Chat, Budget } from './chat.js'
export type Completion = { chat?: Chat; prompt: string; maxTokens: number; temperature: number; seed?: number }
export type Phase = 'Waiting' | 'Sent' | 'Streaming' | 'Completed' | 'Cancelled' | 'Timed out' | 'Failed'
export type Measurement = {
    deployment: string
    id: string
    phase: Phase
    queued: number
    sent?: number
    first?: number
    last?: number
    ended?: number
    inputTokens?: number
    outputTokens?: number
    finish?: string
    kind?: 'Chat' | 'Completion' | 'Preview'
    planned?: number
    omitted?: number
    maxTokens?: number
    cacheRequested?: boolean
    cached?: number
    promptMs?: number
    decodeMs?: number
    decoded?: number
}
export type Frame = Measurement & { budget?: Budget; offset: number; text: string; detail: string }
export type Command =
    | { action: 'clear'; deployment: string }
    | { action: 'send'; deployment: string; input: Completion }
    | { action: 'read'; deployment: string; id: string; offset: number }
    | { action: 'cancel' | 'release'; deployment: string; id: string }
export type Reply = { error: string } | { id: string } | { frame: Frame } | { ok: true }
export const outputLimit = 262144
export const historyLimit = 16
