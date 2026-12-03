FUNCTION KS_FlyMedian : REAL
(*中位数:与Python statistics.median语义一致——奇数取正中,偶数取中间两值的平均*)
(*插入排序会打乱入参缓冲区,窗口<=64,代价可忽略|Yang.zj+用于新飞点检测 2026.10.24.191149*)
VAR_INPUT
	pBuf	: POINTER TO REAL;(*缓冲区指针*)
	iCnt	: INT;			(*元素个数*)
END_VAR
VAR
	i		: INT;
	j		: INT;
	rTmp	: REAL;
END_VAR
