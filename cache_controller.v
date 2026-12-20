module cache_controller #(
    parameter ADDR_WIDTH  = 32,
    parameter DATA_WIDTH  = 32,
    parameter BLOCK_BYTES = 16,
    parameter NUM_SETS    = 16)
   (input  wire clk,
    input  wire rst_n,  //CPU Interface 
    input  wire cpu_req,
    input  wire cpu_we, //1 = write,0 = read
    input  wire [ADDR_WIDTH-1:0] cpu_addr,
    input  wire [DATA_WIDTH-1:0] cpu_wdata,   //write data (one word)
    output reg  [DATA_WIDTH-1:0] cpu_rdata,
    output reg  cpu_ready,
    output wire hit_flag,
    output reg  mem_req,// Main memory interface
    output reg  mem_we, //1 = write block, 0 = read block
    output reg  [ADDR_WIDTH-1:0] mem_addr,
    output reg  [BLOCK_BYTES*8-1:0] mem_wdata,//block written back on eviction
    input  wire [BLOCK_BYTES*8-1:0] mem_rdata,
    input  wire mem_ready,//1cycle pulse per completed request
    output reg [31:0] hit_count,// Performance counters
    output reg [31:0] miss_count);
    
  
  	//Cache Config.
    localparam OFFSET_BITS= $clog2(BLOCK_BYTES);
    localparam INDEX_BITS= $clog2(NUM_SETS);
    localparam TAG_BITS= ADDR_WIDTH - INDEX_BITS - OFFSET_BITS;
    localparam LINE_BITS= BLOCK_BYTES * 8;
    localparam WORD_BYTES= DATA_WIDTH / 8;
    localparam WORD_OFFSET_BITS= $clog2(WORD_BYTES);
    localparam WORD_SEL_BITS= OFFSET_BITS - WORD_OFFSET_BITS;

  	//FSM States
    localparam STATE_IDLE= 3'b000;
    localparam STATE_LOOKUP= 3'b001;
    localparam STATE_MEM_WAIT= 3'b010;
    localparam STATE_RESPOND= 3'b011;
    localparam STATE_WAIT_RELEASE= 3'b100;
    localparam STATE_WB_WAIT= 3'b101;  //waiting for write-back to finish
    localparam STATE_FETCH_REQ= 3'b110;  //issue the refill read after write-back
    reg [2:0] state;

  	//saved requests
    reg [ADDR_WIDTH-1:0] saved_addr;
    reg saved_we;          
    reg [DATA_WIDTH-1:0] saved_wdata;    
  wire [TAG_BITS-1:0] req_tag = saved_addr[ADDR_WIDTH-1 : INDEX_BITS+OFFSET_BITS];
  
  wire [INDEX_BITS-1:0] req_index = saved_addr[INDEX_BITS+OFFSET_BITS-1 : OFFSET_BITS];
    wire [WORD_SEL_BITS-1:0] word_sel = saved_addr[OFFSET_BITS-1 : WORD_OFFSET_BITS];

  wire [ADDR_WIDTH-1:0] block_addr= {saved_addr[ADDR_WIDTH-1:OFFSET_BITS],{OFFSET_BITS{1'b0}}};

  
  	//Cache storage
	//way0
  	reg valid_0 [0:NUM_SETS-1];
    reg dirty_0 [0:NUM_SETS-1]; 
  	reg [TAG_BITS-1:0] tag_0 [0:NUM_SETS-1];
    reg [LINE_BITS-1:0] data_0 [0:NUM_SETS-1];
    //Way 1
    reg valid_1 [0:NUM_SETS-1];
    reg dirty_1 [0:NUM_SETS-1];  
    reg [TAG_BITS-1:0] tag_1 [0:NUM_SETS-1];
    reg [LINE_BITS-1:0] data_1 [0:NUM_SETS-1];
    //1bit LRU per set value = the way that is LRU (victim)
    reg lru [0:NUM_SETS-1];

  
  	//Tag compare
    wire hit_0 = valid_0[req_index] && (tag_0[req_index] == req_tag);
    wire hit_1 = valid_1[req_index] && (tag_1[req_index] == req_tag);
    assign hit_flag = (state == STATE_LOOKUP) && (hit_0 || hit_1);

    wire [LINE_BITS-1:0] hit_line = hit_0 ? data_0[req_index] : data_1[req_index];
    wire [DATA_WIDTH-1:0] selected_word = hit_line >> (word_sel * DATA_WIDTH);

  	//victim selection
  	wire victim_way = !valid_0[req_index] ? 1'b0 :!valid_1[req_index] ? 1'b1:lru[req_index];

    //does the victim need to be written back?
  	wire victim_needs_wb = victim_way ? (valid_1[req_index] && dirty_1[req_index]):(valid_0[req_index] && dirty_0[req_index]);
    
  	wire [TAG_BITS-1:0] victim_tag= victim_way?tag_1[req_index]: tag_0[req_index];
    wire [LINE_BITS-1:0] victim_data = victim_way ? data_1[req_index] :data_0[req_index];
    //victim address is rebuilt from the OLD tag + this index
    wire [ADDR_WIDTH-1:0] victim_addr = {victim_tag, req_index, {OFFSET_BITS{1'b0}}};

    //replace one word inside a cache line
    function [LINE_BITS-1:0] merge_word;
        input [LINE_BITS-1:0]    line;
        input [WORD_SEL_BITS-1:0] sel;
        input [DATA_WIDTH-1:0]   w;
        begin
            merge_word = line;
            merge_word[sel*DATA_WIDTH +: DATA_WIDTH] = w;
        end
    endfunction

    integer i;
	//FSM
  always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state<= STATE_IDLE;
            saved_addr<= {ADDR_WIDTH{1'b0}};
            saved_we<= 1'b0;
            saved_wdata<= {DATA_WIDTH{1'b0}};
            cpu_ready<= 1'b0;
            cpu_rdata<= {DATA_WIDTH{1'b0}};
            mem_req<= 1'b0;
            mem_we<= 1'b0;
            mem_addr<= {ADDR_WIDTH{1'b0}};
            mem_wdata<= {LINE_BITS{1'b0}};
            hit_count<= 32'd0;
            miss_count<= 32'd0;
            for (i = 0; i < NUM_SETS; i = i + 1) begin
                valid_0[i]<= 1'b0;
                valid_1[i]<= 1'b0;
                dirty_0[i]<= 1'b0;
                dirty_1[i]<= 1'b0;
                lru[i]<= 1'b0;
            end
        end
        else begin
            cpu_ready <= 1'b0;
            case (state)

            STATE_IDLE: begin
                mem_req<= 1'b0;
                mem_we<= 1'b0;
                if (cpu_req) begin
                    saved_addr<= cpu_addr;
                    saved_we<= cpu_we;
                    saved_wdata<= cpu_wdata;
                    state<= STATE_LOOKUP;
                end
            end

            STATE_LOOKUP: begin
                if (hit_0 || hit_1) begin
                    //Hit
                    hit_count<= hit_count + 1'b1;
                    lru[req_index]<= hit_0 ? 1'b1 : 1'b0;
                    if (saved_we) begin
                        //write hit:update cache only,mark dirty
                        if (hit_0) begin
                            data_0[req_index]<=merge_word(data_0[req_index], word_sel, saved_wdata);
                            dirty_0[req_index]<= 1'b1;
                        end
                        else begin
                            data_1[req_index]<= merge_word(data_1[req_index], word_sel, saved_wdata);
                            dirty_1[req_index]<= 1'b1;
                        end
                    end
                    else begin
                        cpu_rdata<= selected_word;
                    end
                    cpu_ready<= 1'b1;
                    state<= STATE_WAIT_RELEASE;
                end
                else begin
                    //Miss
                    miss_count <= miss_count + 1'b1;
                    if (victim_needs_wb) begin
                        //Dirty victim:write it back first
                        mem_addr<=victim_addr;
                        mem_wdata<=victim_data;
                        mem_we<=1'b1;
                        mem_req<=1'b1;
                        state<=STATE_WB_WAIT;
                    end
                    else begin
                        //Clean or invalid victim:just refill
                        mem_addr<= block_addr;
                        mem_we<= 1'b0;
                        mem_req<= 1'b1;
                        state<= STATE_MEM_WAIT;
                    end
                end
            end
            //wait for the dirty block to be accepted by memory
            STATE_WB_WAIT: begin
                if (mem_ready) begin
                    mem_req<= 1'b0;
                    mem_we<= 1'b0;
                    state<= STATE_FETCH_REQ;
                end
            end

            //one cycle with mem_req low, then start the refill read
            STATE_FETCH_REQ: begin
                mem_addr<= block_addr;
                mem_we<= 1'b0;
                mem_req<= 1'b1;
                state<= STATE_MEM_WAIT;
            end
            STATE_MEM_WAIT: begin
                if (mem_ready) begin
                    mem_req<= 1'b0;
                    //write-allocate:if this was a write, merge the CPU word
                    //into the fetched block and mark the line dirty.
                    if (victim_way == 1'b0) begin
                        valid_0[req_index]<= 1'b1;
                        tag_0[req_index]<= req_tag;
                        data_0[req_index]<= saved_we ? merge_word(mem_rdata, word_sel, saved_wdata): mem_rdata;
                        dirty_0[req_index]<= saved_we;
                        lru[req_index]<= 1'b1;
                    end
                    else begin
                        valid_1[req_index]<= 1'b1;
                        tag_1[req_index]<= req_tag;
                        data_1[req_index]<= saved_we ? merge_word(mem_rdata, word_sel, saved_wdata): mem_rdata;
                        dirty_1[req_index]<= saved_we;
                        lru[req_index]<= 1'b0;
                    end
                    state<= STATE_RESPOND;
                end
            end
            STATE_RESPOND: begin
                //line is now in the cache. For reads this returns the word;
                //for writes it simply returns the value just written.
                cpu_rdata<= selected_word;
                cpu_ready<= 1'b1;
                state<= STATE_WAIT_RELEASE;
            end
            STATE_WAIT_RELEASE: begin
                if (!cpu_req) state <= STATE_IDLE;
            end
            default: begin
                state<= STATE_IDLE;
                mem_req<= 1'b0;
                mem_we<= 1'b0;
            end
            endcase
        end
    end
endmodule