# 2-Way-LRU-Cache-Controller
2-way set-associative LRU cache controller in Verilog with write-back, write-allocate policy and a 7-state FSM


## Features
- 2-way set-associative cache with parallel tag comparison
- Exact LRU replacement using one bit per set
- Read and write CPU interface
- Write-back with dirty bits and write-allocate on write misses
- 7-state FSM handling CPU and main-memory handshakes
- Hit and miss counters

## Cache Configuration

| Parameter | Value |
|---|---|
| Address / data width | 32 bits |
| Block size | 16 bytes (128 bits) |
| Number of sets | 16 |
| Ways per set | 2 |
| Total cache lines | 32 |
| Data capacity | 512 bytes |

**Address breakdown (32-bit):**

| Tag | Set index | Word offset | Byte offset |
|---|---|---|---|
| [31:8] | [7:4] | [3:2] | [1:0] |

## How It Works

**LRU policy:** Each set has one LRU bit that points to the victim way. An invalid way is always chosen first. If both ways are valid, the way indicated by the LRU bit is replaced.

**Read/write behaviour:**
- **Read hit:** returns the selected 32-bit word and updates LRU.
- **Read miss:** fetches the 128-bit block from memory (writes back the dirty victim first, if needed).
- **Write hit:** merges the new word into the cached block and sets the dirty bit. Memory is not updated immediately.
- **Write miss:** fetches the block, merges the new word, allocates it in the cache and marks it dirty.

**Dirty eviction:** a modified victim block is written to main memory (using its old tag) before the new block is fetched.

**FSM states:** `IDLE`, `LOOKUP`, `MEM_WAIT`, `RESPOND`, `WAIT_RELEASE`, `WB_WAIT`, `FETCH_REQ`

## Repository Structure
```
├── cache_controller.v        # RTL design
├── tb_cache_controller.v     # Testbench with behavioral memory model
└── README.md
```

## Simulation
Run it online on EDA Playground: [link](https://edaplayground.com/x/is2s)

Or locally with Icarus Verilog:
```
iverilog -o sim cache_controller.v tb_cache_controller.v
vvp sim
```

**Test scenarios covered:**
- Cold read miss followed by a read hit
- Word selection within a block
- Write hit (dirty bit set, memory update deferred)
- LRU eviction and dirty block write-back
- Write miss with write-allocate
- Hit/miss counter checks



## Current Status and Future Work
The design is verified at RTL level through simulation. Planned next steps:
- Complete regression testing
- Vivado synthesis and FPGA integration
- Resource, timing and power analysis
- Hit-ratio evaluation on different workloads
- BRAM mapping and pipelining
