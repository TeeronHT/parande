// Bounded GGUF v2/v3 reader. All positions are absolute byte offsets.
import { ModelError, type ModelInfo, type Tensor } from '../core/models.js'

type Read = (position: number, bytes: number) => Promise<Uint8Array>
const decoder = new TextDecoder('utf-8', { fatal: true })
const maxDirectory = 128 * 1024 * 1024
function requireValue(ok: unknown, message = 'Invalid or truncated GGUF directory.'): asserts ok {
    if (!ok) throw new ModelError(message)
}

// GGML type ID -> name, elements per block, on-disk bytes per block.
// Rejected encodings must never be assigned an approximate byte size.
const blocks: Record<number, [string, number, number]> = {
    0: ['F32', 1, 4],
    1: ['F16', 1, 2],
    2: ['Q4_0', 32, 18],
    3: ['Q4_1', 32, 20],
    6: ['Q5_0', 32, 22],
    7: ['Q5_1', 32, 24],
    8: ['Q8_0', 32, 34],
    9: ['Q8_1', 32, 36],
    10: ['Q2_K', 256, 84],
    11: ['Q3_K', 256, 110],
    12: ['Q4_K', 256, 144],
    13: ['Q5_K', 256, 176],
    14: ['Q6_K', 256, 210],
    15: ['Q8_K', 256, 292],
    16: ['IQ2_XXS', 256, 66],
    17: ['IQ2_XS', 256, 74],
    18: ['IQ3_XXS', 256, 98],
    19: ['IQ1_S', 256, 50],
    20: ['IQ4_NL', 32, 18],
    21: ['IQ3_S', 256, 110],
    22: ['IQ2_S', 256, 82],
    23: ['IQ4_XS', 256, 136],
    24: ['I8', 1, 1],
    25: ['I16', 1, 2],
    26: ['I32', 1, 4],
    27: ['I64', 1, 8],
    28: ['F64', 1, 8],
    29: ['IQ1_M', 256, 56],
    30: ['BF16', 1, 2],
    34: ['TQ1_0', 256, 54],
    35: ['TQ2_0', 256, 66],
    39: ['MXFP4', 32, 17],
}
const widths = [1, 1, 2, 2, 4, 4, 4, 1, 0, 0, 8, 8, 8]
class Cursor {
    pos = 0
    private base = 0
    private page: Uint8Array = new Uint8Array(0)
    constructor(
        readonly size: number,
        private read: Read,
        private signal: AbortSignal,
    ) {}
    skip(n: number) {
        requireValue(Number.isSafeInteger(n) && n >= 0 && this.pos + n <= this.size)
        requireValue(this.pos + n <= maxDirectory, 'GGUF directory exceeds the 128 MiB inspection limit.')
        this.pos += n
    }
    async take(n: number) {
        this.signal.throwIfAborted()
        const start = this.pos
        this.skip(n)
        if (this.pos > this.base + this.page.length) {
            this.base = start
            const length = Math.min(Math.max(65536, n), this.size - start, maxDirectory - start)
            const chunk = await this.read(start, length)
            requireValue(chunk.length === length)
            this.page = chunk
        }
        return new DataView(this.page.buffer, this.page.byteOffset + start - this.base, n)
    }
    async u32() {
        return (await this.take(4)).getUint32(0, true)
    }
    async u64() {
        const n = Number((await this.take(8)).getBigUint64(0, true))
        requireValue(Number.isSafeInteger(n))
        return n
    }
    async text(limit: number) {
        const n = await this.u64()
        requireValue(n <= limit, 'GGUF string exceeds its size limit.')
        let text: string
        const data = await this.take(n)
        try {
            text = decoder.decode(data)
        } catch {
            throw new ModelError('Invalid UTF-8 in GGUF metadata.')
        }
        requireValue(!/[\p{Cc}\p{Cf}]/u.test(text), 'Invalid characters in GGUF name.')
        return text
    }
    async scalar(type: number) {
        const n = widths[type]
        requireValue(n, 'Unsupported GGUF metadata type.')
        const d = await this.take(n)
        switch (type) {
            case 0:
                return d.getUint8(0)
            case 1:
                return d.getInt8(0)
            case 2:
                return d.getUint16(0, true)
            case 3:
                return d.getInt16(0, true)
            case 4:
                return d.getUint32(0, true)
            case 5:
                return d.getInt32(0, true)
            case 10:
                return Number(d.getBigUint64(0, true))
            case 11:
                return Number(d.getBigInt64(0, true))
            case 7:
                requireValue(d.getUint8(0) <= 1)
        }
    }
}

export async function inspectGGUF(size: number, read: Read, signal: AbortSignal): Promise<ModelInfo> {
    requireValue(Number.isSafeInteger(size) && size >= 24, 'Expected a GGUF model file.')
    const r = new Cursor(size, read, signal)
    requireValue((await r.u32()) === 0x46554747, 'Expected a GGUF model file.')
    const version = await r.u32()
    requireValue(version === 2 || version === 3, 'Only little-endian GGUF v2 and v3 are supported.')
    const count = await r.u64(),
        keys = await r.u64()
    requireValue(count > 0 && count <= 32768 && keys <= 16384, 'Unsupported GGUF tensor or metadata count.')
    const meta = new Map<string, number | string | undefined>()
    let strings = 0
    for (let i = 0; i < keys; i++) {
        const key = await r.text(512)
        requireValue(key && !meta.has(key), 'Duplicate or empty GGUF metadata key.')
        const type = await r.u32()
        let value: string | number | undefined
        if (type === 8) {
            if (['general.name', 'general.architecture', 'general.version', 'general.type'].includes(key))
                value = await r.text(1024)
            else r.skip(await r.u64())
        } else if (type === 9) {
            const item = await r.u32(),
                length = await r.u64()
            requireValue(length <= 32000000, 'Excessive GGUF array length.')
            if (item === 8) {
                strings += length
                requireValue(strings <= 2000000, 'Excessive string array length.')
                for (let j = 0; j < length; j++) r.skip(await r.u64())
            } else {
                requireValue(widths[item], 'Unsupported GGUF array element type.')
                r.skip(length * widths[item])
            }
        } else value = await r.scalar(type)
        meta.set(key, value)
    }
    const architecture = meta.get('general.architecture')
    requireValue(
        typeof architecture === 'string' && /^[a-zA-Z0-9_.-]{1,96}$/.test(architecture),
        'Missing or invalid model architecture.',
    )
    requireValue(
        !meta.has('general.type') || meta.get('general.type') === 'model',
        'Only standalone GGUF models are supported.',
    )
    const number = (key: string, fallback?: number) => {
        if (!meta.has(key)) return fallback
        const n = meta.get(key)
        requireValue(typeof n === 'number' && Number.isSafeInteger(n) && n >= 0)
        return n
    }
    requireValue(
        number('split.count', 1) === 1 &&
            number('split.no', 0) === 0 &&
            number('split.tensors.count', count) === count,
        'Split GGUF models are not supported. Choose a single complete file.',
    )
    const alignment = number('general.alignment', 32)!
    requireValue(alignment >= 8 && alignment <= 65536 && alignment % 8 === 0, 'Invalid GGUF alignment.')
    const tensors: Tensor[] = [],
        spans: [number, number][] = [],
        names = new Set<string>(),
        types: Record<string, number> = {}
    let parameters = 0,
        weightBytes = 0
    for (let i = 0; i < count; i++) {
        const name = await r.text(64)
        requireValue(name && !names.has(name), 'Duplicate or empty tensor name.')
        names.add(name)
        const rank = await r.u32()
        requireValue(rank >= 1 && rank <= 4, 'Invalid tensor rank.')
        const dimensions: number[] = []
        let elements = 1
        for (let j = 0; j < rank; j++) {
            const dim = await r.u64()
            elements *= dim
            requireValue(dim > 0 && Number.isSafeInteger(elements), 'Invalid tensor dimensions.')
            dimensions.push(dim)
        }
        const typeID = await r.u32()
        const layout = blocks[typeID]
        requireValue(layout, 'Unsupported tensor encoding ' + typeID + '.')
        const [type, block, storage] = layout
        requireValue(dimensions[0] % block === 0, 'Invalid quantized tensor width.')
        const offset = await r.u64(),
            bytes = (elements / block) * storage
        requireValue(offset % alignment === 0 && offset + bytes <= size, 'Invalid tensor offset or size.')
        spans.push([offset, offset + bytes])
        parameters += elements
        requireValue(Number.isSafeInteger(parameters))
        weightBytes += bytes
        types[type] = (types[type] ?? 0) + 1
        tensors.push({ name, dimensions, type, bytes })
    }
    const data = Math.ceil(r.pos / alignment) * alignment
    let end = 0
    for (const [start, stop] of spans.sort((a, b) => a[0] - b[0])) {
        requireValue(start >= end && stop <= size - data, 'Overlapping or truncated tensor data.')
        end = stop
    }
    // Some architectures store a separate value for each layer.
    const key = (suffix: string) => {
        const n = meta.get(architecture + '.' + suffix)
        return typeof n === 'number' && Number.isSafeInteger(n) && n > 0 ? n : undefined
    }
    const name = meta.get('general.name'),
        revision = meta.get('general.version')
    return {
        version,
        architecture,
        name: typeof name === 'string' ? name : undefined,
        revision: revision == null ? undefined : String(revision),
        context: key('context_length'),
        blocks: key('block_count'),
        embedding: key('embedding_length'),
        heads: key('attention.head_count'),
        kvHeads: key('attention.head_count_kv'),
        parameters,
        weightBytes,
        types,
        tensors,
    }
}
