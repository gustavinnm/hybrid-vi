"""Index the game's RDS5 texture banks and prepare known BC textures as PC DDS."""

import argparse
import ctypes as ct
import hashlib
import json
import shutil
import struct
import sys
import zlib
from collections import Counter
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path


ETPF_RECORD = struct.Struct("<4I")


@dataclass(frozen=True)
class Chunk:
    disk_offset: int
    decoded_offset: int
    mode: int


def bank(stream, file_size):
    header = stream.read(16)
    if len(header) != 16:
        raise ValueError("Cabeçalho RDS5 incompleto.")
    magic, count, size_and_version = struct.unpack("<4sIQ", header)
    decoded_size = size_and_version & ((1 << 56) - 1)
    table_end = 16 + count * 8
    if magic != b"RDS5" or size_and_version >> 56 != 0x16:
        raise ValueError("Variante RDS5 fora da versão validada (0x16).")
    if not 2 <= count <= 1_000_000 or table_end >= file_size:
        raise ValueError("Quantidade de entradas RDS5 inválida.")
    table = stream.read(count * 8)
    if len(table) != count * 8:
        raise ValueError("Índice RDS5 incompleto.")
    chunks = [
        Chunk((value & 0xFFFFFF) << 8, ((value >> 30) & 0x3FFFFF) << 12, (value >> 24) & 63)
        for (value,) in struct.iter_unpack("<Q", table)
    ]
    first, end = chunks[0], chunks[-1]
    if (
        first.disk_offset != ((table_end + 255) & ~255)
        or first.decoded_offset != 0
        or end.disk_offset != file_size
        or end.decoded_offset != decoded_size
        or any(
            a.disk_offset >= b.disk_offset or a.decoded_offset >= b.decoded_offset
            for a, b in zip(chunks, chunks[1:])
        )
    ):
        raise ValueError("Posições ou tamanhos do índice RDS5 inconsistentes.")
    stream.seek(first.disk_offset)
    metadata = stream.read(16)
    if len(metadata) != 16:
        raise ValueError("Cabeçalho ETPF incompleto.")
    magic, version, textures, extra_bytes = struct.unpack("<4sIII", metadata)
    # The title reads a 16-byte description and an 8-byte entry per texture
    # before advancing by the trailing byte count (IDA sub_143BDD340).
    descriptor_bytes = textures * ETPF_RECORD.size
    lookup_bytes = textures * 8
    if magic != b"ETPF" or 16 + descriptor_bytes + lookup_bytes + extra_bytes > chunks[1].disk_offset - first.disk_offset:
        raise ValueError("Metadados ETPF inconsistentes.")
    return chunks, {"etpf_version": version, "textures": textures,
                    "etpf_table_bytes": descriptor_bytes, "etpf_lookup_bytes": lookup_bytes,
                    "etpf_extra_bytes": extra_bytes}


def read_chunk(stream, chunks, index, *, with_payload_size=False):
    if not 0 <= index < len(chunks) - 1:
        raise ValueError("Bloco fora do índice RDS5.")
    chunk, end = chunks[index:index + 2]
    encoded_size = end.disk_offset - chunk.disk_offset
    decoded_size = end.decoded_offset - chunk.decoded_offset
    if max(encoded_size, decoded_size) > 64 << 20:
        raise ValueError("Bloco acima do limite de preparação de 64 MiB.")
    stream.seek(chunk.disk_offset)
    data = stream.read(encoded_size)
    if len(data) != encoded_size:
        raise ValueError("Bloco incompleto.")
    if chunk.mode == 0x20:
        codec = zlib.decompressobj()
        result = codec.decompress(data, decoded_size + 1)
        if not codec.eof or len(result) != decoded_size:
            raise ValueError("Fluxo zlib incompatível com o tamanho declarado.")
        return (result, len(data) - len(codec.unused_data)) if with_payload_size else result
    if chunk.mode == 0 and encoded_size == decoded_size:
        return (data, len(data)) if with_payload_size else data
    raise ValueError(f"Modo RDS5 {chunk.mode:#x} ainda sem decodificador validado.")


class ResourceDesc(ct.Structure):
    _fields_ = [
        ("dimension", ct.c_uint32), ("alignment", ct.c_uint64), ("width", ct.c_uint64),
        ("height", ct.c_uint32), ("depth_or_array", ct.c_uint16), ("mips", ct.c_uint16),
        ("format", ct.c_uint32), ("samples", ct.c_uint32), ("quality", ct.c_uint32),
        ("layout", ct.c_uint32), ("flags", ct.c_uint32),
    ]


@lru_cache(maxsize=1)
def load_dll(dll_path):
    dll = ct.WinDLL(str(dll_path.resolve(strict=True)))
    dll.PcXgSetSeriesS.argtypes = [ct.c_uint32]
    dll.PcXgSetSeriesS.restype = None
    dll.XGCreateTextureComputer.argtypes = [ct.POINTER(ResourceDesc), ct.POINTER(ct.c_void_p)]
    dll.XGCreateTextureComputer.restype = ct.c_int32
    dll.PcXgDetileSubresource.argtypes = [
        ct.c_void_p, ct.c_uint32, ct.c_uint32, ct.c_void_p, ct.c_size_t,
        ct.c_void_p, ct.c_size_t, ct.c_uint32, ct.c_uint32,
    ]
    dll.PcXgDetileSubresource.restype = ct.c_int32
    return dll


def pc_rows(dll_path, data, width, height, format_id, block_bytes, swizzle, series_s):
    dll = load_dll(dll_path)
    dll.PcXgSetSeriesS(series_s)
    desc = ResourceDesc(3, 0, width, height, 1, 1, format_id, 1, 0, 0x100 | swizzle, 0)
    handle = ct.c_void_p()
    status = dll.XGCreateTextureComputer(ct.byref(desc), ct.byref(handle))
    if status != 0:
        raise ValueError(f"Descrição XG recusada ({status & 0xFFFFFFFF:#x}).")
    try:

        source = ct.create_string_buffer(data, len(data))
        row_bytes = ((width + 3) // 4) * block_bytes
        rows = (height + 3) // 4
        row_pitch = (row_bytes + 255) & ~255
        output = ct.create_string_buffer(row_pitch * rows)
        status = dll.PcXgDetileSubresource(
            handle, 0, 0, source, len(data), output, len(output), row_pitch, row_pitch * rows,
        )
        if status != 0:
            raise ValueError(f"Bloco incompatível com a descrição XG ({status & 0xFFFFFFFF:#x}).")
        # DDS stores packed BC rows. The native DLL writes D3D12 upload rows.
        if row_bytes == row_pitch:
            return output.raw
        return b"".join(output[i:i + row_bytes] for i in range(0, len(output), row_pitch))
    finally:
        methods = ct.cast(handle, ct.POINTER(ct.POINTER(ct.c_void_p)))[0]
        ct.WINFUNCTYPE(ct.c_uint32, ct.c_void_p)(methods[1])(handle)


BC = {"bc1": (71, 8), "bc3": (77, 16), "bc5": (83, 16), "bc7": (98, 16)}
ADDITIONAL_BC = {80: (80, 8), 95: (95, 16), 96: (96, 16)}
CHAIN_BC = {71: 8, 72: 8, 77: 16, 78: 16, 80: 8, 83: 16, 95: 16, 96: 16, 98: 16, 99: 16}
THREE_CHUNK_SWIZZLES = {
    (0x00200003, 0, 0): 10,  # SW_64KB_D
    (0x01200003, 0x01080008, 0x1A8): 5,  # SW_4KB_S
    (0x02200003, 0x01880007, 0x564): 5,
    (0x02200003, 0x00D00006, 0x502): 5,
}


def dds(width, height, format_id, data, *, mips=1, top_size=None):
    pixel_format = struct.pack("<II4s5I", 32, 4, b"DX10", 0, 0, 0, 0, 0)
    flags = 0x81007 | (0x20000 if mips > 1 else 0)
    header = struct.pack("<18I", 124, flags, height, width, len(data) if top_size is None else top_size,
                         0, mips, *([0] * 11))
    caps = struct.pack("<5I", 0x1000 | (0x400008 if mips > 1 else 0), 0, 0, 0, 0)
    dx10 = struct.pack("<5I", format_id, 3, 0, 1, 0)
    return b"DDS " + header + pixel_format + caps + dx10 + data


def index_banks(root):
    packages = []
    for path in sorted(root.rglob("*.ttpf")):
        with path.open("rb") as stream:
            size = path.stat().st_size
            chunks, metadata = bank(stream, size)
        packages.append({
            "file": path.relative_to(root).as_posix(),
            "size_bytes": size,
            "decoded_address_space_bytes": chunks[-1].decoded_offset,
            "chunks_by_mode": dict(sorted(Counter(item.mode for item in chunks[:-1]).items())),
            **metadata,
        })
    if not packages:
        raise ValueError("Nenhum arquivo .ttpf encontrado.")
    print(json.dumps(packages, indent=2, ensure_ascii=False))


def bank_sources(root, pack_root=None):
    for path in sorted(root.rglob("*.ttpf")):
        yield path, path.relative_to(root)
    if pack_root is not None:
        if not pack_root.is_dir():
            raise ValueError(f"Pasta de pacotes ausente: {pack_root}")
        for path in sorted(pack_root.glob("*/data/ttdb/**/*.ttpf")):
            yield path, Path("pack") / path.relative_to(pack_root)


def report_coverage(root, catalog, extra_catalog=None, include_extra=False, pack_root=None):
    """Count known layouts and installed DDS without decoding bank payloads."""
    prepared = {}
    consoles = set()
    for index, tag, extra in ((catalog, "PCBC7", False), (extra_catalog, "PCBC", True)):
        if index is None:
            continue
        with index.open(encoding="utf-8") as stream:
            header = stream.readline().rstrip("\r\n").split("\t")
            if len(header) != 3 or header[:2] != [tag, "1"] or header[2] not in ("series-s", "series-x"):
                raise ValueError(f"Cabeçalho do catálogo {tag} inválido.")
            consoles.add(header[2])
            for line in stream:
                fields = line.rstrip("\r\n").split("\t")
                if len(fields) != (9 if extra else 8):
                    raise ValueError(f"Entrada inválida no catálogo {tag}.")
                width, height = map(int, fields[:2])
                format_id = int(fields[8]) if extra else 98
                key = (fields[6], int(fields[7]), width, height, format_id)
                asset = Path(fields[5])
                if asset.anchor or ".." in asset.parts or asset.suffix.lower() != ".dds":
                    raise ValueError(f"Caminho inválido no catálogo {tag}.")
                prepared.setdefault(key, []).append(index.parent / asset)
    if len(consoles) > 1:
        raise ValueError("Catálogos de consoles diferentes não podem ser somados.")
    include_extra = include_extra or extra_catalog is not None
    totals = Counter()
    formats = Counter()
    packages = []
    for path, relative in bank_sources(root, pack_root):
        name = relative.as_posix().lower()
        counts = Counter()
        with path.open("rb") as stream:
            chunks, metadata = bank(stream, path.stat().st_size)
            counts["declared_records"] = metadata["textures"]
            for extra in ((False, True) if include_extra else (False,)):
                for _, i, width, height, size, format_id, _ in bc_records(stream, chunks, metadata, extra):
                    counts["verified_extra_layout_records" if extra else "verified_bc7_layout_records"] += 1
                    formats[format_id] += 1
                    key = (name, chunks[i].disk_offset, width, height, format_id)
                    if any(asset.is_file() and asset.stat().st_size == size + 148
                           for asset in prepared.get(key, ())):
                        counts["present_in_catalog"] += 1
                    else:
                        counts["remaining_dds_bytes"] += size + 148
        totals.update(counts)
        packages.append({"bank": name, "etpf_version": metadata["etpf_version"], **counts})
    if not packages:
        raise ValueError("Nenhum arquivo .ttpf encontrado.")
    report = {"banks": len(packages), "totals": totals, "packages": packages}
    if include_extra:
        report["candidates_by_dxgi_format"] = dict(sorted(formats.items()))
    print(json.dumps(report, indent=2, ensure_ascii=False))


def export_texture(args):
    if not all(0 < n <= 16384 for n in (args.width, args.height)) or not 0 <= args.swizzle < 32:
        raise ValueError("Dimensões ou swizzle inválidos.")
    format_id, block_bytes = BC[args.format]
    if ((args.width + 3) // 4) * ((args.height + 3) // 4) * block_bytes > 64 << 20:
        raise ValueError("A textura excede o limite de preparação de 64 MiB.")
    with args.bank.open("rb") as stream:
        chunks, _ = bank(stream, args.bank.stat().st_size)
        data = read_chunk(stream, chunks, args.chunk)
    if not 0 <= args.offset < len(data):
        raise ValueError("Offset do recurso fora do bloco decodificado.")
    rows = pc_rows(args.dll, data[args.offset:], args.width, args.height, format_id, block_bytes,
                   args.swizzle, args.console == "series-s")
    with args.output.open("xb") as stream:
        stream.write(dds(args.width, args.height, format_id, rows))


def bcpack_receipts(path):
    receipts = {}
    if path:
        for record in json.loads(path.read_text(encoding="utf-8")):
            if record["crc_matches"]:
                receipts.setdefault(record["bank"], {})[record["offset"]] = record
    return receipts


@lru_cache(maxsize=1)
def bcpack_decoder(path):
    decoder = ct.WinDLL(str(path.resolve(strict=True))).PcStreamUnpackBcpack
    decoder.argtypes = [ct.c_uint32, ct.c_char_p, ct.c_size_t, ct.c_void_p, ct.c_size_t]
    decoder.restype = ct.c_uint32
    return decoder


def texture_payload(stream, chunks, index, receipt, stream_dll):
    chunk, end = chunks[index:index + 2]
    if chunk.mode == 0x20:
        result, payload = read_chunk(stream, chunks, index, with_payload_size=True)
        return result, payload, 1
    decoded_size = end.decoded_offset - chunk.decoded_offset
    payload = receipt["source_size"]
    if (not 0 < payload <= min(64 << 20, end.disk_offset - chunk.disk_offset)
        or not 0 < decoded_size <= 64 << 20 or decoded_size != receipt["decoded_size"]):
        raise ValueError("Tamanho BCPack diverge da solicitação verificada.")
    stream.seek(chunk.disk_offset)
    raw = stream.read(payload)
    result = ct.create_string_buffer(decoded_size)
    bc = chunk.mode // 4
    if (len(raw) != payload or bcpack_decoder(stream_dll)(bc, raw, payload, result, decoded_size)
        or zlib.crc32(result) != receipt["decoded_crc32"]):
        raise ValueError(f"Dados BCPack divergentes no offset {chunk.disk_offset:#x}.")
    return result.raw, payload, bc * 2


def bc_records(stream, chunks, metadata, extra=False, receipts=None, additional_bc=False):
    # These one-mip ETPF records use DXGI format in bits 3–9 and
    # reference a complete zlib chunk in 64KB display swizzle.
    if metadata["etpf_version"] != 634:
        return
    formats = {71: (71, 8), 72: (71, 8), 77: (77, 16), 78: (77, 16), 83: (83, 16), 99: (98, 16)} if extra else {98: (98, 16)}
    if additional_bc:
        formats = ADDITIONAL_BC
    elif receipts is not None:
        formats[98] = (98, 16)
    stream.seek(chunks[0].disk_offset + 16)
    table = stream.read(metadata["etpf_table_bytes"])
    by_page = {chunk.decoded_offset >> 12: i for i, chunk in enumerate(chunks[:-1])}
    for index, (dimensions, encoding, page, details) in enumerate(ETPF_RECORD.iter_unpack(table)):
        fmt = formats.get((encoding >> 3) & 0x7F)
        if fmt is None or encoding & ~0x3F8 != 0x00200001 or dimensions >> 28 or details != 0:
            continue
        i = by_page.get(page)
        if i is None:
            continue
        chunk = chunks[i]
        if receipts is not None:
            receipt = receipts.get(chunk.disk_offset)
            if receipt is None or (receipt["mode"], receipt["fmt"]) != (chunk.mode, (encoding >> 3) & 0x7F):
                continue
        elif chunk.mode != 0x20:
            continue
        width = (dimensions & 0x3FFF) + 1
        height = ((dimensions >> 14) & 0x3FFF) + 1
        format_id, block_bytes = fmt
        size = ((width + 3) // 4) * ((height + 3) // 4) * block_bytes
        if size == chunks[i + 1].decoded_offset - chunks[i].decoded_offset:
            yield 16 + index * ETPF_RECORD.size, i, width, height, size, format_id, block_bytes


def mip_chains(stream, chunks, metadata):
    if metadata["etpf_version"] != 634:
        return
    stream.seek(chunks[0].disk_offset + 16)
    records = list(ETPF_RECORD.iter_unpack(stream.read(metadata["etpf_table_bytes"])))
    pages = {chunk.decoded_offset >> 12: i for i, chunk in enumerate(chunks)}
    for ordinal, ((dimensions, encoding, page, details), following) in enumerate(zip(records, records[1:])):
        # These variants have three independent chunks in smallest-to-largest
        # order. The following descriptor bounds the span, including when the
        # page field also carries storage flags in its upper bits.
        swizzle = THREE_CHUNK_SWIZZLES.get((encoding & ~0x3F8, details, page >> 21))
        if dimensions >> 28 or swizzle is None:
            continue
        format_id = (encoding >> 3) & 0x7F
        block = CHAIN_BC.get(format_id)
        first = pages.get(page & 0x1FFFFF)
        end = pages.get(following[2] & 0x1FFFFF)
        if block is None or first is None or first == 0 or end != first + 3:
            continue
        width = (dimensions & 0x3FFF) + 1
        height = ((dimensions >> 14) & 0x3FFF) + 1
        levels = []
        for mip in range(3):
            w, h = max(1, width >> mip), max(1, height >> mip)
            size = ((w + 3) // 4) * ((h + 3) // 4) * block
            i = end - mip - 1
            if (chunks[i].mode != 0x20 or size != chunks[i + 1].decoded_offset - chunks[i].decoded_offset):
                break
            levels.append((i, w, h, size))
        if len(levels) == 3:
            yield ordinal, format_id, block, swizzle, levels


def stage_mips(args):
    args.output.mkdir(parents=True, exist_ok=True)
    budget = args.max_new_mib << 20
    reserve = args.keep_free_gib << 30
    entries = []
    rejected = []
    added = 0
    known = set()
    for catalog in args.exclude_catalog:
        for line in catalog.read_text(encoding="utf-8-sig").splitlines()[1:]:
            fields = line.split("\t")
            known.add((fields[6].lower(), int(fields[7])))
    priority = set(args.prioritize_bank)
    banks = sorted(bank_sources(args.root, args.pack_root),
                   key=lambda item: (item[1].as_posix() not in priority, "terrain" not in item[1].parts, item[1]))
    for path, relative in banks:
        with path.open("rb") as stream:
            chunks, metadata = bank(stream, path.stat().st_size)
            for ordinal, format_id, block, swizzle, levels in mip_chains(stream, chunks, metadata):
                if known and all((relative.as_posix().lower(), chunks[i].disk_offset) in known for i, *_ in levels):
                    continue
                asset = relative.with_suffix("") / f"record-{ordinal:06x}.dds"
                target = args.output / asset
                size = sum(level[3] for level in levels) + 148
                if not target.exists():
                    if added + size > budget:
                        continue
                    if shutil.disk_usage(args.output).free < reserve + size:
                        raise ValueError("Reserva do volume atingida.")
                rows = []
                for i, w, h, _ in levels:
                    packed = read_chunk(stream, chunks, i)
                    if format_id in (98, 99) and 0 in packed[::16]:
                        rejected.append({"bank": relative.as_posix(), "record": ordinal, "chunk": i,
                                         "reason": "Bloco BC7 sem modo válido."})
                        break
                    try:
                        rows.append(pc_rows(args.dll, packed, w, h, format_id, block, swizzle, args.console == "series-s"))
                    except ValueError as error:
                        rejected.append({"bank": relative.as_posix(), "record": ordinal, "chunk": i, "reason": str(error)})
                        break
                if len(rows) != len(levels):
                    continue
                _, width, height, top_size = levels[0]
                payload = dds(width, height, format_id, b"".join(rows), mips=len(levels), top_size=top_size)
                if len(payload) != size:
                    raise ValueError(f"Tamanho DDS divergente: {asset}")
                if target.exists():
                    if target.read_bytes() != payload:
                        raise ValueError(f"DDS existente diverge do banco: {target}")
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with target.open("xb") as file:
                        file.write(payload)
                    added += size
                entries.append({"bank": relative.as_posix(), "record": ordinal, "file": asset.as_posix(),
                                "format": format_id, "swizzle": swizzle, "size_bytes": size, "sha256": hashlib.sha256(payload).hexdigest(),
                                "mips": [{"offset": chunks[i].disk_offset, "width": w, "height": h, "bytes": n}
                                         for i, w, h, n in levels]})
    manifest = args.output / "mips.json"
    temporary = manifest.with_suffix(".json.tmp")
    manifest_data = {"console": args.console, "entries": entries, "rejected": rejected}
    temporary.write_text(json.dumps(manifest_data, indent=2) + "\n", encoding="utf-8")
    temporary.replace(manifest)
    print(f"{len(entries)} DDS de 3 níveis preparados para validação. {added / (1 << 20):.1f} MiB novos.")
    if rejected:
        print(f"{len(rejected)} descritores recusados, registrados no manifesto.")


def texture_digests(dll_path):
    codec = ct.WinDLL(str(dll_path.resolve(strict=True)))
    digest = codec.PcStreamBlake3
    digest.argtypes = [ct.c_char_p, ct.c_size_t, ct.c_void_p]
    digest.restype = ct.c_int32

    def blake3(data):
        output = ct.create_string_buffer(32)
        if digest(data, len(data), output) != 0:
            raise ValueError("Falha ao calcular o BLAKE3 do recurso.")
        return output.raw.hex()

    return blake3


def quick_sample(data):
    h = 0xCBF29CE484222325
    for start in (0, max(0, len(data) // 2 - 8), len(data) - 16):
        for value in data[start:start + 16]:
            h = ((h ^ value) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def index_mips(args):
    manifest = json.loads((args.stage / "mips.json").read_text(encoding="utf-8"))
    if manifest["console"] != args.console:
        raise ValueError("A origem e o catálogo precisam usar o mesmo console.")
    banks = {}
    for row in manifest["entries"]:
        records = banks.setdefault(row["bank"], {})
        if row["record"] in records:
            raise ValueError("Descritor repetido no manifesto de mips.")
        records[row["record"]] = row
    if not banks:
        raise ValueError("Manifesto de mips vazio.")

    blake3 = texture_digests(args.stream_dll)
    index = [f"PCBC\t1\t{args.console}"]
    sources = [f"PCBC7-SOURCE\t2\t{args.console}"]
    used = set()
    for name in ("prepared.tsv", "prepared-extra.tsv", "prepared-bcpack.tsv", "prepared-bc4-bc6.tsv"):
        entry_file = args.output / name
        if not entry_file.is_file():
            continue
        for line in entry_file.read_text(encoding="utf-8").splitlines()[1:]:
            fields = line.split("\t")
            used.add((fields[6], int(fields[7])))

    for path, relative in bank_sources(args.root, args.pack_root):
        bank_name = relative.as_posix()
        pending = banks.pop(bank_name, {})
        if not pending:
            continue
        with path.open("rb") as stream:
            identity = path.stat()
            written = identity.st_mtime_ns // 100 + 116444736000000000
            chunks, metadata = bank(stream, identity.st_size)
            for ordinal, fmt, block, swizzle, levels in mip_chains(stream, chunks, metadata):
                row = pending.pop(ordinal, None)
                if row is None:
                    continue
                original_path = relative.with_suffix("") / f"record-{ordinal:06x}.dds"
                full = (args.stage / original_path).read_bytes()
                if row["file"] != original_path.as_posix() or row["format"] != fmt or row["swizzle"] != swizzle \
                    or hashlib.sha256(full).hexdigest() != row["sha256"]:
                    raise ValueError(f"DDS de mips divergente: {original_path}")
                packed_rows = []
                for mip, (i, w, h, size) in enumerate(levels):
                    chunk_offset = chunks[i].disk_offset
                    end = chunks[i + 1].disk_offset
                    original, payload_size = read_chunk(stream, chunks, i, with_payload_size=True)
                    pixels = pc_rows(args.dll, original, w, h, fmt, block, swizzle, args.console == "series-s")
                    packed_rows.append(pixels)
                    normal_format = {72: 71, 78: 77, 99: 98}.get(fmt, fmt)
                    asset = Path("mips") / relative.with_suffix("") / f"record-{ordinal:06x}-{mip}.dds"
                    target = args.output / asset
                    if (bank_name.lower(), chunk_offset) in used:
                        continue
                    used.add((bank_name.lower(), chunk_offset))
                    prepared = dds(w, h, normal_format, pixels)
                    if target.exists():
                        if target.read_bytes() != prepared:
                            raise ValueError(f"Nível existente diverge: {asset}")
                    else:
                        if shutil.disk_usage(args.output).free < (args.keep_free_gib << 30) + len(prepared):
                            raise ValueError("Reserva do volume atingida antes de publicar o catálogo de mips.")
                        target.parent.mkdir(parents=True, exist_ok=True)
                        with target.open("xb") as file:
                            file.write(prepared)
                    columns = (w, h, quick_sample(original), blake3(original), blake3(prepared), asset.as_posix(),
                               bank_name.lower(), chunk_offset, normal_format)
                    index.append("\t".join(map(str, columns)))
                    source = (bank_name.lower(), chunk_offset, end - chunk_offset, payload_size, size,
                              identity.st_size, written, 1, swizzle)
                    sources.append("\t".join(map(str, source)))
                _, w, h, size = levels[0]
                if full != dds(w, h, fmt, b"".join(packed_rows), mips=len(levels), top_size=size):
                    raise ValueError(f"Os níveis divergem do banco: {original_path}")
            if pending:
                raise ValueError(f"Descritores de mips ausentes: {bank_name}")
    if banks or len(index) == 1:
        raise ValueError("Bancos ausentes ou catálogo de mips vazio.")
    for filename, lines in (("prepared-mips-sources.tsv", sources), ("prepared-mips.tsv", index)):
        destination = args.output / filename
        temporary = destination.with_suffix(".tsv.tmp")
        temporary.write_text("\n".join(lines) + "\n", encoding="utf-8")
        temporary.replace(destination)
    print(f"{len(index) - 1} níveis DDS conferidos e ligados aos offsets dos bancos.")


def export_banks(args):
    # Preserve enough room for the runtime's backing and Windows' pagefile.
    reserve = args.keep_free_gib << 30
    args.output.mkdir(parents=True, exist_ok=True)
    bcpack = args.verified_bcpack is not None
    extra = args.extra or args.additional_bc
    suffix = "-extra" if extra else ""
    if args.additional_bc:
        suffix = "-bc4-bc6"
    elif bcpack:
        suffix = "-bcpack"
    manifest = args.output / f"indice{suffix}.jsonl"
    completed = {}
    verified = bcpack_receipts(args.verified_bcpack)
    if bcpack and (not verified or args.stream_dll is None):
        raise ValueError("Informe solicitações verificadas e --stream-dll para preparar BCPack.")
    if args.resume and manifest.exists():
        with manifest.open(encoding="utf-8") as index:
            for line in index:
                entry = json.loads(line)
                completed[entry["file"]] = entry
    with manifest.open("a" if args.resume else "x", encoding="utf-8", buffering=1) as index:
        added = 0
        banks = sorted(bank_sources(args.root, args.pack_root),
                       key=lambda item: ((extra or bcpack) and item[0].parent.name != "terrain", item[1]))
        for path, relative in banks:
            with path.open("rb") as stream:
                chunks, metadata = bank(stream, path.stat().st_size)
                receipts = verified.get(relative.as_posix(), {}) if bcpack else None
                for offset, i, width, height, size, format_id, block_bytes in bc_records(stream, chunks, metadata, extra or bcpack, receipts, args.additional_bc):
                    asset = relative.with_suffix("") / f"registro-{offset:06x}.dds"
                    destination = args.output / asset
                    record = {
                        "bank": relative.as_posix(), "record_offset": offset, "chunk": i,
                        "width": width, "height": height, "dxgi_format": format_id, "mips": 1,
                        "size_bytes": size + 148, "file": asset.as_posix(),
                    }
                    prior = completed.get(asset.as_posix())
                    if prior is not None:
                        if prior != record or destination.stat().st_size != record["size_bytes"]:
                            raise ValueError(f"Arquivo divergente do índice: {destination}")
                        continue
                    if args.max_new_mib and added + record["size_bytes"] > args.max_new_mib << 20:
                        print(f"Lote encerrado após {added / (1 << 20):.1f} MiB novos.")
                        return
                    if shutil.disk_usage(args.output).free < reserve + record["size_bytes"]:
                        raise ValueError(f"Reserva de {args.keep_free_gib} GiB atingida. Use --resume para continuar.")
                    data, _, _ = texture_payload(stream, chunks, i, (receipts or {}).get(chunks[i].disk_offset), args.stream_dll)
                    # A BC7 block mode is encoded by its first set bit.
                    if format_id == 98 and 0 in data[::16]:
                        continue
                    rows = pc_rows(args.dll, data, width, height, format_id, block_bytes, 10, args.console == "series-s")
                    payload = dds(width, height, format_id, rows)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    if args.resume and destination.exists():
                        if destination.read_bytes() != payload:
                            raise ValueError(f"Arquivo existente diverge da conversão: {destination}")
                    else:
                        with destination.open("xb") as output:
                            output.write(payload)
                    index.write(json.dumps(record, ensure_ascii=False) + "\n")
                    added += record["size_bytes"]


def runtime_index(args):
    """Recheck the existing DDS against the exact source before indexing it."""
    blake3 = texture_digests(args.stream_dll)

    pending = {}
    bcpack = args.verified_bcpack is not None
    verified = bcpack_receipts(args.verified_bcpack)
    extra = args.extra or args.additional_bc
    suffix = "-extra" if extra else ""
    if args.additional_bc:
        suffix = "-bc4-bc6"
    elif bcpack:
        suffix = "-bcpack"
    manifest = args.output / f"indice{suffix}.jsonl"
    with manifest.open(encoding="utf-8") as stream:
        for line in stream:
            record = json.loads(line)
            pending.setdefault(record["bank"], {})[record["record_offset"]] = record
    index = [f"{'PCBC' if extra or bcpack else 'PCBC7'}\t1\t{args.console}"]
    sources = [f"PCBC7-SOURCE\t2\t{args.console}"]
    for path, relative in bank_sources(args.root, args.pack_root):
        bank_name = relative.as_posix()
        records = pending.get(bank_name)
        if records is None:
            continue
        with path.open("rb") as stream:
            chunks, metadata = bank(stream, path.stat().st_size)
            receipts = verified.get(bank_name, {}) if bcpack else None
            for offset, i, width, height, size, format_id, block_bytes in bc_records(stream, chunks, metadata, extra or bcpack, receipts, args.additional_bc):
                record = records.pop(offset, None)
                if record is None:
                    continue
                asset = (relative.with_suffix("") /
                         f"registro-{offset:06x}.dds").as_posix()
                if ((i, width, height, size + 148, asset) !=
                    (record["chunk"], record["width"], record["height"], record["size_bytes"], record["file"])):
                    raise ValueError(f"Registro de textura mudou em {bank_name} no offset {offset:#x}.")
                original, payload_size, options = texture_payload(stream, chunks, i, (receipts or {}).get(chunks[i].disk_offset), args.stream_dll)
                pc = (args.output / asset).read_bytes()
                if record["dxgi_format"] != format_id:
                    raise ValueError(f"Formato do registro mudou: {asset}")
                rows = pc_rows(args.dll, original, width, height, format_id, block_bytes, 10, args.console == "series-s")
                if pc != dds(width, height, format_id, rows):
                    raise ValueError(f"DDS diverge do banco original: {asset}")
                columns = (width, height, quick_sample(original), blake3(original),
                           blake3(pc), asset, bank_name.lower(), chunks[i].disk_offset)
                if extra or bcpack:
                    columns += (format_id,)
                index.append("\t".join(map(str, columns)))
                disk_size = chunks[i + 1].disk_offset - chunks[i].disk_offset
                identity = path.stat()
                # Windows FILETIME epoch and units, as reported by MetadataExt.
                written = identity.st_mtime_ns // 100 + 116444736000000000
                source = (bank_name.lower(), chunks[i].disk_offset, disk_size, payload_size, size, identity.st_size, written)
                if options != 1:
                    source += (options,)
                sources.append("\t".join(map(str, source)))
        del pending[bank_name]
        if records:
            raise ValueError(f"Registros ausentes do banco {bank_name}.")
    if pending or len(index) == 1:
        raise ValueError("Bancos do manifesto ausentes ou índice vazio.")
    destination = args.output / f"prepared{suffix}.tsv"
    temporary = destination.with_suffix(".tsv.tmp")
    with temporary.open("w", encoding="utf-8", newline="\n") as stream:
        stream.write("\n".join(index) + "\n")
    temporary.replace(destination)
    source_destination = args.output / f"prepared{suffix}-sources.tsv"
    source_temporary = source_destination.with_suffix(".tsv.tmp")
    with source_temporary.open("w", encoding="utf-8", newline="\n") as stream:
        stream.write("\n".join(sources) + "\n")
    source_temporary.replace(source_destination)
    print(f"{len(index) - 1} DDS conferidos para carregamento em jogo.")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest="command", required=True)
    scan = commands.add_parser("scan", help="Lista os índices RDS5/ETPF sem ler os payloads.")
    scan.add_argument("root", type=Path)
    coverage = commands.add_parser("coverage", help="Conta quais registros já têm uma conversão BC7 validada.")
    coverage.add_argument("root", type=Path)
    coverage.add_argument("--catalog", type=Path)
    coverage.add_argument("--extra-catalog", type=Path)
    coverage.add_argument("--include-extra", action="store_true")
    coverage.add_argument("--pack-root", type=Path)
    export = commands.add_parser("export-bc", help="Exporta uma textura BC 2D de um mip com layout conhecido.")
    export.add_argument("bank", type=Path)
    export.add_argument("output", type=Path)
    export.add_argument("--dll", type=Path, required=True)
    export.add_argument("--chunk", type=int, required=True)
    export.add_argument("--offset", type=int, default=0)
    export.add_argument("--width", type=int, required=True)
    export.add_argument("--height", type=int, required=True)
    export.add_argument("--format", choices=BC, required=True)
    export.add_argument("--swizzle", type=lambda value: int(value, 0), required=True)
    export.add_argument("--console", choices=("series-s", "series-x"), required=True)
    mips = commands.add_parser("stage-mips", help="Prepara cadeias de três mips em um catálogo de validação separado.")
    mips.add_argument("root", type=Path)
    mips.add_argument("output", type=Path)
    mips.add_argument("--pack-root", type=Path)
    mips.add_argument("--dll", type=Path, required=True)
    mips.add_argument("--console", choices=("series-s", "series-x"), required=True)
    mips.add_argument("--keep-free-gib", type=int, default=5, choices=range(1, 65), metavar="GIB")
    mips.add_argument("--max-new-mib", type=int, default=64, choices=range(1, 65537), metavar="MIB")
    mips.add_argument("--prioritize-bank", action="append", default=[], metavar="CAMINHO")
    mips.add_argument("--exclude-catalog", type=Path, action="append", default=[],
                      help="Pula cadeias cujos níveis já constam do catálogo indicado.")
    mip_index = commands.add_parser("index-mips", help="Publica cada mip verificado pelo banco e pelo offset de origem.")
    mip_index.add_argument("root", type=Path)
    mip_index.add_argument("stage", type=Path)
    mip_index.add_argument("output", type=Path)
    mip_index.add_argument("--pack-root", type=Path)
    mip_index.add_argument("--dll", type=Path, required=True)
    mip_index.add_argument("--stream-dll", type=Path, required=True)
    mip_index.add_argument("--console", choices=("series-s", "series-x"), required=True)
    mip_index.add_argument("--keep-free-gib", type=int, default=5, choices=range(1, 65), metavar="GIB")
    batch = commands.add_parser("export-banks-bc7", help="Prepara os registros BC7 2D reconhecidos.")
    batch.add_argument("root", type=Path)
    batch.add_argument("output", type=Path)
    batch.add_argument("--dll", type=Path, required=True)
    batch.add_argument("--console", choices=("series-s", "series-x"), required=True)
    batch.add_argument("--keep-free-gib", type=int, default=3, choices=range(1, 65), metavar="GIB")
    batch.add_argument("--resume", action="store_true", help="Reutiliza os arquivos já registrados.")
    batch.add_argument("--max-new-mib", type=int, choices=range(0, 65537), default=0, metavar="MIB")
    batch.add_argument("--pack-root", type=Path)
    batch_format = batch.add_mutually_exclusive_group()
    batch_format.add_argument("--extra", action="store_true", help="Prepara formatos BC adicionais em catálogo separado.")
    batch_format.add_argument("--additional-bc", action="store_true", help="Prepara BC4 e BC6H em pasta separada para validação.")
    batch_format.add_argument("--verified-bcpack", type=Path, help="Solicitações BCPack verificadas por CRC no cache do título.")
    batch.add_argument("--stream-dll", type=Path)
    index = commands.add_parser("index-runtime", help="Indexa o lote conferido para carregamento em jogo.")
    index.add_argument("root", type=Path)
    index.add_argument("output", type=Path)
    index.add_argument("--dll", type=Path, required=True)
    index.add_argument("--stream-dll", type=Path, required=True)
    index.add_argument("--console", choices=("series-s", "series-x"), required=True)
    index.add_argument("--pack-root", type=Path)
    index_format = index.add_mutually_exclusive_group()
    index_format.add_argument("--extra", action="store_true")
    index_format.add_argument("--additional-bc", action="store_true")
    index_format.add_argument("--verified-bcpack", type=Path)
    args = cli.parse_args()
    try:
        if args.command == "scan":
            index_banks(args.root)
        elif args.command == "coverage":
            report_coverage(args.root, args.catalog, args.extra_catalog, args.include_extra, args.pack_root)
        elif args.command == "export-banks-bc7":
            export_banks(args)
        elif args.command == "stage-mips":
            stage_mips(args)
        elif args.command == "index-mips":
            index_mips(args)
        elif args.command == "index-runtime":
            runtime_index(args)
        else:
            export_texture(args)
    except (OSError, ValueError, zlib.error) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
