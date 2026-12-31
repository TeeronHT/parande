// A standalone synthetic GGUF directory and tensor payload. No downloaded model.
export const u32 = (n: number) => {
    const b = Buffer.alloc(4)
    b.writeUInt32LE(n)
    return b
}
export const u64 = (n: number) => {
    const b = Buffer.alloc(8)
    b.writeBigUInt64LE(BigInt(n))
    return b
}
export const str = (s: string) => Buffer.concat([u64(Buffer.byteLength(s)), Buffer.from(s)])
export const kv = (k: string, v: string | number) =>
    Buffer.concat([
        str(k),
        typeof v === 'number' ? Buffer.concat([u32(4), u32(v)]) : Buffer.concat([u32(8), str(v)]),
    ])
export function fixture(
    options: {
        name?: string
        extra?: Buffer[]
        version?: number
        offset?: number
        quant?: number
        dim?: number
        rank?: number
        repeat?: number
    } = {},
) {
    const meta = [
        kv('general.architecture', 'llama'),
        kv('general.name', options.name ?? 'Parande · Test model'),
        kv('general.version', '1.0'),
        kv('llama.context_length', 4096),
        kv('llama.block_count', 1),
        kv('llama.embedding_length', 256),
        kv('llama.attention.head_count', 8),
        kv('llama.attention.head_count_kv', 2),
        Buffer.concat([
            str('tokenizer.ggml.tokens'),
            u32(9),
            u32(8),
            u64(3),
            str('one'),
            str('two'),
            str('three'),
        ]),
        ...(options.extra ?? []),
    ]
    const n = options.repeat ?? 1
    const directory = [
        Buffer.from('GGUF'),
        u32(options.version ?? 3),
        u64(n + 1),
        u64(meta.length),
        ...meta,
        str('output_norm.weight'),
        u32(1),
        u64(256),
        u32(0),
        u64(0),
    ]
    for (let i = 0; i < n; i++)
        directory.push(
            str('blk.' + i + '.attn_q.weight'),
            u32(options.rank ?? 2),
            u64(options.dim ?? 256),
            u64(8),
            u32(options.quant ?? 12),
            u64(options.offset ?? 1024 + 1152 * i),
        )
    const header = Buffer.concat(directory)
    return Buffer.concat([header, Buffer.alloc(((32 - (header.length % 32)) % 32) + 1024 + 1152 * n)])
}
