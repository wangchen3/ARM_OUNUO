FUNCTION_BLOCK KS_FB_GetError_Arc
VAR_INPUT
	i_xEn: BOOL;
	i_iUnitMax: INT;
	i_byGetErrMode: BYTE;(*获取误差方式，
	1：读取金刚来的误差
	2：读取月光宝盒/月光宝盒PRO来的误差
	*)
	i_aiAlarm_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*后续换成全局输入的变量*)
	i_aiAlarm_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*后续换成全局输入的变量*)
	i_aiAdjust_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*修正量*)
	i_aiAdjust_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*修正量*)
	
	i_abyAverageNum_V: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差平均次数*)
	i_abyAverageNum_H: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差平均次数*)
	//2026.4.11.150236 误差显示平均
	i_abyAverageNum_V_Display: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差显示平均次数*)
	i_abyAverageNum_H_Display: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差显示平均次数*)
	i_pstStSysParam								: POINTER TO StSysParam;	
END_VAR
VAR_OUTPUT
	o_xEn: BOOL;
	o_iNoEr: INT;
	o_astStErrParam_Use: ARRAY [1..MAX_UNIT_NUM] OF StErrParam_Use;
END_VAR
VAR
	iN: INT;
	aiError_and_Sts_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*读取的来自金刚/月光宝盒PRO的误差及状态*)
	aiError_and_Sts_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*读取的来自金刚/月光宝盒PRO的误差及状态*)
	iTemp: WORD;
	aiError_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向误差列表*)
	aiError_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向误差列表*)
	abyErrSts: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的纵横向误差状态*)
	abyIndex_V: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	abyIndex_H: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	axValid_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	axValid_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	axFlag_Refresh_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差刷新标志*)
	axFlag_Refresh_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差刷新标志*)
	axFlag_Check_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差校验位*)
	axFlag_Check_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差校验位*)
	axFlag_PreRefresh_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	axFlag_PreRefresh_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	afbKS_FB_PickOutFakePoint_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_PickOutFakePoint;(*误差飞点处理*)
	afbKS_FB_PickOutFakePoint_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_PickOutFakePoint;	
	afbKS_FB_AverageErr_Arc_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;(*误差平均处理*)
	afbKS_FB_AverageErr_Arc_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;	
	//2026.4.11.150050+
	afbKS_FB_AverageErr_Arc_V_Display: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;(*误差平均处理@界面显示*)
	afbKS_FB_AverageErr_Arc_H_Display: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;	
	
	aiError_V_Res_Display: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向显示误差列表*)
	aiError_H_Res_Display: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向显示误差列表*)
	//2026.5.9.110955
	axFakePoint_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;
	axFakePoint_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;
	
	aiError_V_Res: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向误差列表*)
	aiError_H_Res: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向误差列表*)
	abyIndex_V_Pre: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	abyIndex_H_Pre: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	iUnitNR: INT;
	iStationId: INT;
	dwOFST2: DWORD;
	iRtn: INT;
	stStProtocol_PDU_Up_Rd: StParam_PDU_Up;
	pstStCMD_F05_: POINTER TO StPdu_Up_05;
	pbyTemp: POINTER TO BYTE;
	wCHK_Up_Calc: WORD;
	dwCheckSumVal: DWORD;
	abyBuf_PduCmd_rcv: ARRAY [1..MAX_PDU_CMD_BYTES_UP] OF BYTE; (* 2021.12.4.163129/hdp/读取 *)
	xtest: BOOL;
	aiResult_VFollowpre_1stDerivate: ARRAY [1..MAX_UNIT_NUM] OF INT;
	
	//alTime: ARRAY [1..10] OF LTIME;
	abyBuf_PduCmd_rcv_All: ARRAY [1..1000] OF BYTE;
	
	//新飞点剔除:每色组纵横各一个独立实例(总开关gc_xUseNewFlyRemove在GCL)|Yang.zj+用于新飞点检测 2026.10.24.191149
	afbKS_FlyRemove_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FlyRemove;
	afbKS_FlyRemove_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FlyRemove;
	aiError_V_Fly: ARRAY [1..MAX_UNIT_NUM] OF INT;(*剔除后送平均的纵向误差*)
	aiError_H_Fly: ARRAY [1..MAX_UNIT_NUM] OF INT;(*剔除后送平均的横向误差*)
	xFlyNewFrame: BOOL;(*本周期该色组是否来了新帧*)
	xFlyReset: BOOL;(*该色组剔除器复位请求*)
	aiFlyMarkModePre: ARRAY [1..MAX_UNIT_NUM] OF INT;(*上次色标排列模式*)
	abyFlySignalPre: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*上次RGB信号通道*)
	axFlyHorEnPre: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*上次横向开关*)
END_VAR
