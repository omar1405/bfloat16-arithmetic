`timescale 1ns/1ps
// Vector-driven bench of the operators with three operands or a result that is
// not a float: fused multiply-add, compare, classify and integer conversion.
// Each vector line is: reset valid a b c expected expected_flags (hex but the first two).
module tb_float_ops;
    parameter integer OP = 0; // 0 fma, 1 compare, 2 classify, 3 to integer, 4 from integer
    parameter integer EXP_W = 8;
    parameter integer FRAC_W = 7;
    parameter integer INT_W = 16;
    parameter integer MODE = 0; // compare: SIGNALING. to integer: TOWARD_ZERO
    parameter integer LATENCY = 1;
    localparam integer F_W = 1+EXP_W+FRAC_W;
    localparam integer A_W = OP == 4 ? INT_W : F_W;
    localparam integer Y_W = OP == 0 ? F_W : OP == 1 ? 4 : OP == 2 ? 10 : OP == 3 ? INT_W : F_W;

    reg clk = 0;
    reg rst = 1;
    reg s_valid = 0;
    reg [A_W-1:0] a = 0;
    reg [F_W-1:0] b = 0, c = 0;
    wire m_valid;
    wire [Y_W-1:0] result;
    wire [3:0] flags;
    reg [Y_W-1:0] expected = 0;
    reg [3:0] expected_flags = 0;
    reg [Y_W+3:0] history [0:LATENCY];
    reg [LATENCY:0] valid_history = 0;
    reg [2047:0] file_name;
    integer fd, status, cycles, checked, step;
    integer reset_field, valid_field;

    always #5 clk = !clk;

    generate
        if (OP == 0) begin : fma_op
            fp_fma #(.EXP_W(EXP_W), .FRAC_W(FRAC_W), .LATENCY(LATENCY)) dut (
                .clk(clk), .rst(rst), .s_valid(s_valid), .a(a), .b(b), .c(c),
                .m_valid(m_valid), .result(result), .flags(flags)
            );
        end else if (OP == 1) begin : compare_op
            fp_compare #(
                .EXP_W(EXP_W), .FRAC_W(FRAC_W), .SIGNALING(MODE), .LATENCY(LATENCY)
            ) dut (
                .clk(clk), .rst(rst), .s_valid(s_valid), .a(a), .b(b),
                .m_valid(m_valid), .result(result), .flags(flags)
            );
        end else if (OP == 2) begin : classify_op
            fp_classify #(.EXP_W(EXP_W), .FRAC_W(FRAC_W), .LATENCY(LATENCY)) dut (
                .clk(clk), .rst(rst), .s_valid(s_valid), .a(a),
                .m_valid(m_valid), .result(result)
            );
            assign flags = 4'b0000;
        end else if (OP == 3) begin : to_int_op
            fp_to_int #(
                .EXP_W(EXP_W), .FRAC_W(FRAC_W), .INT_W(INT_W), .TOWARD_ZERO(MODE),
                .LATENCY(LATENCY)
            ) dut (
                .clk(clk), .rst(rst), .s_valid(s_valid), .a(a),
                .m_valid(m_valid), .result(result), .flags(flags)
            );
        end else begin : from_int_op
            fp_from_int #(
                .EXP_W(EXP_W), .FRAC_W(FRAC_W), .INT_W(INT_W), .LATENCY(LATENCY)
            ) dut (
                .clk(clk), .rst(rst), .s_valid(s_valid), .a(a),
                .m_valid(m_valid), .result(result), .flags(flags)
            );
        end
    endgenerate

    task check_cycle;
        begin
            @(posedge clk);
            if (LATENCY == 0) begin
                valid_history[0] = s_valid && !rst;
                history[0] = {expected,expected_flags};
            end
            if (m_valid !== valid_history[0])
                begin $display("FAIL"); $display("valid mismatch cycle %0d actual %b expected %b", cycles, m_valid, valid_history[0]); $finish; end
            if (m_valid) begin
                if ({result,flags} !== history[0])
                    begin $display("FAIL"); $display("cycle %0d got %h flags %h expected %h", cycles, result, flags, history[0]); $finish; end
                checked = checked+1;
            end
            if (rst) begin
                valid_history = 0;
            end else if (LATENCY > 0) begin
                for (step=0; step<LATENCY-1; step=step+1) begin
                    history[step] = history[step+1];
                    valid_history[step] = valid_history[step+1];
                end
                history[LATENCY-1] = {expected,expected_flags};
                valid_history[LATENCY-1] = s_valid;
            end
            cycles = cycles+1;
        end
    endtask

    initial begin
        if (!$value$plusargs("vectors=%s", file_name))
            begin $display("FAIL"); $display("missing +vectors=FILE"); $finish; end
        fd = $fopen(file_name, "r");
        if (fd == 0) begin $display("FAIL"); $display("could not open vector file"); $finish; end
        cycles = 0;
        checked = 0;
        @(posedge clk);
        while (!$feof(fd)) begin
            @(negedge clk);
            status = $fscanf(fd, "%d %d %h %h %h %h %h\n",
                reset_field, valid_field, a, b, c, expected, expected_flags);
            if (status != 7) begin $display("FAIL"); $display("bad vector at cycle %0d", cycles); $finish; end
            rst = reset_field != 0;
            s_valid = valid_field != 0;
            check_cycle;
        end
        $fclose(fd);
        repeat (LATENCY+1) begin
            @(negedge clk);
            rst = 0;
            s_valid = 0;
            check_cycle;
        end
        if (checked == 0 || valid_history != 0)
            begin $display("FAIL"); $display("empty regression or incomplete drain"); $finish; end
        $display("PASS %0d checked results, %0d sampled cycles", checked, cycles);
        $finish;
    end
endmodule
