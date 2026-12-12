// Unsigned right shift, preserving the OR of all discarded bits in bit zero.
module fp_shift_right_jam #(
    parameter integer W = 11,
    parameter integer SHIFT_W = 11
) (
    input wire [W-1:0] value,
    input wire [SHIFT_W-1:0] distance,
    output wire [W-1:0] shifted
);
    localparam integer FULL_LEVELS = $clog2(W);
    localparam integer LEVELS = SHIFT_W < FULL_LEVELS ? SHIFT_W : FULL_LEVELS;
    wire [W-1:0] levels [0:LEVELS];
    genvar i;

    assign levels[0] = value;
    generate
        for (i = 0; i < LEVELS; i = i+1) begin : stage
            assign levels[i+1] = distance[i]
                ? (levels[i] >> (1 << i)) | {{(W-1){1'b0}}, |levels[i][(1 << i)-1:0]}
                : levels[i];
        end
        if (SHIFT_W > LEVELS) begin : high_distance
            assign shifted = |distance[SHIFT_W-1:LEVELS]
                ? {{(W-1){1'b0}}, |value} : levels[LEVELS];
        end else begin : small_distance
            assign shifted = levels[LEVELS];
        end
    endgenerate
endmodule
