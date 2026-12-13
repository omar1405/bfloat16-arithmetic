// Parallel left shifter. Shift a nonzero unsigned word until its MSB is set.
module fp_normalize #(
    parameter integer W = 11,
    parameter integer COUNT_W = $clog2(W)
) (
    input wire [W-1:0] value,
    output wire [W-1:0] normalized,
    output wire [COUNT_W-1:0] distance
);
    localparam integer PAD_W = 1 << COUNT_W;
    // Each entry depends only on the one before it. Some Verilator versions treat
    // the whole array as one signal and report a loop.
    /* verilator lint_off UNOPTFLAT */
    wire [PAD_W-1:0] levels [0:COUNT_W];
    /* verilator lint_on UNOPTFLAT */
    genvar i;

    assign levels[0] = {value, {(PAD_W-W){1'b0}}};
    assign normalized = levels[COUNT_W][PAD_W-1 -: W];

    generate
        for (i = 0; i < COUNT_W; i = i+1) begin : stage
            assign distance[COUNT_W-1-i] =
                ! (|levels[i][PAD_W-1 -: (PAD_W >> (i+1))]);
            assign levels[i+1] = distance[COUNT_W-1-i]
                ? levels[i] << (PAD_W >> (i+1)) : levels[i];
        end
    endgenerate
endmodule
