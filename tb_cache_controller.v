`timescale 1ns / 1ps

module tb_cache_controller;

    // Parameters matching DUT
    localparam ADDR_WIDTH  = 32;
    localparam DATA_WIDTH  = 32;
    localparam BLOCK_BYTES = 16;
    localparam NUM_SETS    = 16;
    localparam LINE_BITS   = BLOCK_BYTES * 8;

    // Clock and Reset
    reg clk;
    reg rst_n;

    // CPU Interface
    reg cpu_req;
    reg cpu_we;
    reg  [ADDR_WIDTH-1:0] cpu_addr;
    reg  [DATA_WIDTH-1:0] cpu_wdata;
    wire [DATA_WIDTH-1:0] cpu_rdata;
    wire cpu_ready;
    wire hit_flag;
    //Main Memory Interface
    wire mem_req;
    wire mem_we;
    wire [ADDR_WIDTH-1:0] mem_addr;
    wire [LINE_BITS-1:0]  mem_wdata;
    reg  [LINE_BITS-1:0]  mem_rdata;
    reg                   mem_ready;

    // Performance Counters
    wire [31:0] hit_count;
    wire [31:0] miss_count;

    // Instantiate DUT
    cache_controller #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (DATA_WIDTH),
        .BLOCK_BYTES(BLOCK_BYTES),
        .NUM_SETS   (NUM_SETS)
    ) dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .cpu_req   (cpu_req),
        .cpu_we    (cpu_we),
        .cpu_addr  (cpu_addr),
        .cpu_wdata (cpu_wdata),
        .cpu_rdata (cpu_rdata),
        .cpu_ready (cpu_ready),
        .hit_flag  (hit_flag),
        .mem_req   (mem_req),
        .mem_we    (mem_we),
        .mem_addr  (mem_addr),
        .mem_wdata (mem_wdata),
        .mem_rdata (mem_rdata),
        .mem_ready (mem_ready),
        .hit_count (hit_count),
        .miss_count(miss_count)
    );

    // 100 MHz Clock (10 ns period)
    initial clk = 0;
    always #5 clk = ~clk;

   	// Simulated Main Memory (1024 words = 4 KB, word-addressed)
    reg [31:0] main_mem [0:1023];
    integer    mem_delay_cnt;
    integer    wb_count;
    integer    fetch_count;

    // Initialize memory with recognizable pattern: mem[word_idx] = 32'hA000_0000 + byte_addr
    integer idx;
    initial begin
        for (idx = 0; idx < 1024; idx = idx + 1) begin
            main_mem[idx] = 32'hA000_0000 + (idx * 4);
        end
    end

    // Memory Responder Model (3-cycle latency, 1-cycle mem_ready pulse)
    wire [9:0] mem_word_base = mem_addr[11:2];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_ready     <= 1'b0;
            mem_rdata     <= {LINE_BITS{1'b0}};
            mem_delay_cnt <= 0;
            wb_count      <= 0;
            fetch_count   <= 0;
        end else begin
            mem_ready <= 1'b0; // Default single-cycle pulse
            if (mem_req && !mem_ready) begin
                if (mem_delay_cnt < 2) begin
                    mem_delay_cnt <= mem_delay_cnt + 1;
                end else begin
                    mem_delay_cnt <= 0;
                    mem_ready     <= 1'b1;
                    if (mem_we) begin
                        // Write entire 128-bit block (4 x 32-bit words) to main memory
                        main_mem[mem_word_base + 0] <= mem_wdata[31:0];
                        main_mem[mem_word_base + 1] <= mem_wdata[63:32];
                        main_mem[mem_word_base + 2] <= mem_wdata[95:64];
                        main_mem[mem_word_base + 3] <= mem_wdata[127:96];
                        wb_count <= wb_count + 1;
                        $display("[%0t] MEM WRITE-BACK: Addr=0x%08h Data=0x%032h",
                                 $time, mem_addr, mem_wdata);
                    end else begin
                        // Read entire 128-bit block from main memory
                        mem_rdata <= {
                            main_mem[mem_word_base + 3],
                            main_mem[mem_word_base + 2],
                            main_mem[mem_word_base + 1],
                            main_mem[mem_word_base + 0]
                        };
                        fetch_count <= fetch_count + 1;
                        $display("[%0t] MEM FETCH:      Addr=0x%08h", $time, mem_addr);
                    end
                end
            end else begin
                mem_delay_cnt <= 0;
            end
        end
    end

   	// CPU Bus Functional Model Tasks
    task cpu_read(input [31:0] addr, input [31:0] expected_data);
      begin
            @(posedge clk);
            cpu_req   <= 1'b1;
            cpu_we    <= 1'b0;
            cpu_addr  <= addr;
            cpu_wdata <= 32'd0;

            // Wait for cpu_ready
            wait (cpu_ready === 1'b1);
            #1; // Sample cleanly after posedge
            if (cpu_rdata !== expected_data) begin
                $display("ERROR [READ] Addr=0x%08h | Got=0x%08h | Expected=0x%08h",
                         addr, cpu_rdata, expected_data);
                $stop;
            end else begin
                $display("[%0t] PASS  [READ] Addr=0x%08h | Data=0x%08h | Hits=%0d Misses=%0d",
                         $time, addr, cpu_rdata, hit_count, miss_count);
            end

            // Release handshake
            @(posedge clk);
            cpu_req <= 1'b0;
            @(posedge clk);
        end
    endtask
    task cpu_write(input [31:0] addr, input [31:0] data);
        begin
            @(posedge clk);
            cpu_req   <= 1'b1;
            cpu_we    <= 1'b1;
            cpu_addr  <= addr;
            cpu_wdata <= data;
            // Wait for cpu_ready
            wait (cpu_ready === 1'b1);
            #1;
            $display("[%0t] PASS [WRITE] Addr=0x%08h | Data=0x%08h | Hits=%0d Misses=%0d",
                     $time, addr, data, hit_count, miss_count);
            // Release handshake
            @(posedge clk);
            cpu_req <= 1'b0;
            cpu_we  <= 1'b0;
            @(posedge clk);
        end
    endtask

  // Test Sequence
    // Address Breakdown (32-bit):
    //   [31:8] Tag | [7:4] Set Index | [3:2] Word Sel | [1:0] Byte Offset
    //   0x0000_0000 -> Tag=0, Set=0, Word=0
    //   0x0000_0100 -> Tag=1, Set=0, Word=0 (Maps to Set 0!)
    //   0x0000_0200 -> Tag=2, Set=0, Word=0 (Maps to Set 0 -> causes eviction!)
    initial begin
        $dumpfile("cache_wb_tb.vcd");
        $dumpvars(0, tb_cache_controller);

        // Reset
        rst_n     = 1'b0;
        cpu_req   = 1'b0;
        cpu_we    = 1'b0;
        cpu_addr  = 32'd0;
        cpu_wdata = 32'd0;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);
        $display("\n--- TEST 1: Cold Read Miss & Spatial Locality Hit (Set 0, Way 0) ---");
        cpu_read(32'h0000_0000, 32'hA000_0000); // Cold miss -> fills Set 0, Way 0
        cpu_read(32'h0000_0004, 32'hA000_0004); // Hit in same 16B line (Word 1)
        cpu_read(32'h0000_000C, 32'hA000_000C); // Hit in same 16B line (Word 3)
        $display("\n--- TEST 2: Write Hit & Write-Back Verification ---");
        cpu_write(32'h0000_0004, 32'hDEAD_BEEF); // Write hit -> updates Way 0, marks dirty
        if (main_mem[1] !== 32'hA000_0004) begin
            $display("ERROR: Main memory updated prematurely on a write-back cache!");
            $stop;
        end
        cpu_read(32'h0000_0004, 32'hDEAD_BEEF);  // Read hit returns new cached word

        $display("\n--- TEST 3: Write Miss (Write-Allocate) into Set 0, Way 1 ---");
        cpu_write(32'h0000_0108, 32'hCAFE_BABE); // Miss -> fetches 0x100 block into Way 1, merges Word 2, marks dirty
        cpu_read(32'h0000_0100, 32'hA000_0100);  // Hit -> untouched Word 0 of 0x100 block
        cpu_read(32'h0000_0108, 32'hCAFE_BABE);  // Hit -> newly written Word 2 of 0x100 block

        $display("\n--- TEST 4: LRU Ordering & Dirty Eviction (Set 0 Full) ---");
        // Currently Set 0 holds:
        //   Way 0: Tag 0 (0x000) [Dirty], LRU victim!
        //   Way 1: Tag 1 (0x100) [Dirty], MRU
        // Accessing Tag 2 (0x200) maps to Set 0 -> must evict Way 0 (0x000) and write it back!
        cpu_read(32'h0000_0200, 32'hA000_0200);

        if (wb_count !== 1) begin
            $display("ERROR: Expected 1 write-back on dirty eviction, got %0d", wb_count);
            $stop;
        end
        if (main_mem[1] !== 32'hDEAD_BEEF) begin
            $display("ERROR: Main memory did not receive write-back data! Got=0x%08h", main_mem[1]);
            $stop;
        end else begin
            $display("PASS: Verified main_mem[0x04] == 0xDEAD_BEEF after write-back!");
        end

        $display("\n--- TEST 5: Re-read Evicted Block (0x000) & Clean Eviction ---");
        // Set 0 now holds:
        //   Way 0: Tag 2 (0x200) [Clean], MRU
        //   Way 1: Tag 1 (0x100) [Dirty], LRU victim
        // First touch Tag 2 (0x200) so it stays MRU; Tag 1 (0x100) remains LRU (Dirty)
        cpu_read(32'h0000_0204, 32'hA000_0204);
       // Now read Tag 0 (0x000) -> evicts Tag 1 (0x100, Dirty -> wb_count becomes 2)
        // and fetches Tag 0 (0x000) back from main memory with 0xDEAD_BEEF intact!
      cpu_read(32'h0000_0004, 32'hDEAD_BEEF);
        if (wb_count !== 2) begin
            $display("ERROR: Expected 2 total write-backs, got %0d", wb_count);
            $stop;
        end
        if (main_mem[(32'h108 >> 2)] !== 32'hCAFE_BABE) begin
            $display("ERROR: Second write-back failed! Got=0x%08h", main_mem[(32'h108 >> 2)]);
            $stop;
        end
        // Now Set 0 holds:
        //  Way 0: Tag 2 (0x200) [Clean], LRU victim!
        //   Way 1: Tag 0 (0x000) [Clean], MRU
        // Evicting Tag 2 (0x200) must NOT trigger a write-back (wb_count must remain 2)
        cpu_read(32'h0000_0300, 32'hA000_0300);
        if (wb_count !== 2) begin
            $display("ERROR: Clean eviction triggered an unnecessary write-back!");
            $stop;
        end else begin
            $display("PASS: Clean eviction bypassed STATE_WB_WAIT (wb_count stayed %0d)!", wb_count);
        end

        $display("ALL TESTS PASSED! Final Hits=%0d | Misses=%0d | WBs=%0d",
                 hit_count, miss_count, wb_count);
        $finish;
    end
endmodule