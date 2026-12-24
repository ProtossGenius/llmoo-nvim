if exists("b:current_syntax")
  finish
endif

syn keyword oomKeyword fn let mut for in if else return weight cache layer prefix import as mapping
syn keyword oomModifier optional fallback init frozen
syn keyword oomInitializer he_normal he_uniform xavier_uniform xavier_normal zeros ones normal uniform
syn keyword oomBoolean true false
syn keyword oomType Config Arch Layer Append Ring Set TrainSpec DatasetSpec OptimizerSpec CheckpointSpec MoeSchedule ServingSchedule int float bool string f32 f16 bf16 i32 i64 q8_0 q4_0 q4_1 q5_0 q4_k q6_k iq4_xs
syn keyword oomBuiltin embedding linear rmsnorm layernorm groupnorm rope_neox rope_2d cache_append cache_ring cache_set
syn keyword oomBuiltin gqa_attention bidir_attention cascade_gqa_attention cross_attention
syn keyword oomBuiltin swiglu geglu relu gelu silu sigmoid tanh exp log sqrt rsqrt sqr square abs neg cos sin clamp softplus
syn keyword oomBuiltin add add_scalar sub mul div maximum minimum scale logit_softcap
syn keyword oomBuiltin reduce_mean reduce_sum reduce_max softmax matmul concat reshape repeat where_cond
syn keyword oomBuiltin slice split slice_qkv spatial_merge conv1d conv2d avg_pool2d max_pool2d upsample2d mean_pool l2_norm transpose
syn keyword oomBuiltin hc_expand hc_pre_mix hc_final_mix hc_inject ple_layer gated_deltanet qsa_attention sparse_moe topk dispatch_experts
syn keyword oomBuiltin dataset optimizer checkpoint train_spec
syn keyword oomBuiltin exists dim uninit max min

syn match oomAttribute /@[a-zA-Z_][a-zA-Z0-9_]*/
syn match oomUseDirective /@use\>/
syn match oomOptimizeDirective /@optimize\>/
syn match oomPipe />>/
syn match oomArrow /->/
syn match oomRange /\.\./
syn match oomNumber /\<\d\+\(\.\d\+\)\?\([eE][+-]\?\d\+\)\?\>/

syn region oomString start=/"/ skip=/\\./ end=/"/
syn match oomComment /\/\/.*$/
syn match oomHashComment /#.*$/
syn match oomShebang /\%1l^#!.*$/
syn region oomBlockComment start=/\/\*/ end=/\*\//

hi def link oomKeyword Keyword
hi def link oomModifier StorageClass
hi def link oomInitializer Constant
hi def link oomBoolean Boolean
hi def link oomType Type
hi def link oomBuiltin Function
hi def link oomUseDirective Include
hi def link oomOptimizeDirective PreProc
hi def link oomAttribute PreProc
hi def link oomPipe Operator
hi def link oomArrow Operator
hi def link oomRange Operator
hi def link oomNumber Number
hi def link oomString String
hi def link oomComment Comment
hi def link oomHashComment Comment
hi def link oomShebang PreProc
hi def link oomBlockComment Comment

let b:current_syntax = "oom"
