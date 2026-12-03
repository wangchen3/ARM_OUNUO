FUNCTION_BLOCK KS_FB_GetError_Arc_1
VAR_INPUT
	i_xEn: BOOL;(*该功能的使能条件*)
	i_iUnitMax: INT;(*有效色组范围1..MAX_UNIT_NUM*)
	i_abyGetErrMode: ARRAY [1..MAX_UNIT_NUM] OF BYTE;
	(*2026.5.10.102830/han.dp/修正接口定义方式:
	bit0 月光宝盒PRO误差源,1有效
	bit1 金刚误差源,1有效
	bit4 相机安装方向-反向/2026.5.24.173347/han.dp
	bit5 逆序/2026.5.24.173354/han.dp
	bit7 用于标记有效位标志; =0表示bit0有效,以月光宝盒PRO的误差作为调整依据; =1表示bit1有效,以金刚误差作为调整参考;
	--------------------------------------------------
	举例: 
	* 16#01来自月光宝盒PRO;
	* 16#82来自视觉,并作为调整依据;
	* 16#03金刚和月光宝盒PRO误差都读,但只以月光宝盒PRO的误差作为调整依据;
	* 16#83金刚和月光宝盒PRO误差都读,但只以金刚的误差作为调整依据;
	*)
	i_aiAlarm_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*后续换成全局输入的变量*)
	i_aiAlarm_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*后续换成全局输入的变量*)
	i_aiAdjust_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*修正量*)
	i_aiAdjust_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*修正量*)
	i_abyAverageNum_V: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差平均次数*)
	i_abyAverageNum_H: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差平均次数*)
	(*统一注释0916+2026.4.11.150236 误差显示平均*)
	i_abyAverageNum_V_Display: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差显示平均次数*)
	i_abyAverageNum_H_Display: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*误差显示平均次数*)	
	i_pstStSysParam								: POINTER TO StSysParam;		
	i_dwKSMatrixMark: DWORD;(*2026.5.24.173538/han.dp/科赛矩阵色标描述/高16bit和低16bit分别为ab值*)
END_VAR
VAR_OUTPUT
	o_xEno: BOOL;
	o_iErNo: INT;
	o_astStErrParam_Use: ARRAY [1..MAX_UNIT_NUM] OF StErrParam_Use;
	o_stSystimeElapsed: SYSTIME;(*2026.5.24.152004/han.dp*)
END_VAR
VAR
	xInitialized_Ref_KSMatrixMark: BOOL := FALSE;
	abyGetErrMode_Ref: ARRAY [1..MAX_UNIT_NUM] OF BYTE := [0];
	dwKSMatrixMark_Ref: DWORD := 0;
	aiRef_KSMatrixMark: ARRAY [1..MAX_UNIT_NUM,1..2] OF INT;(*16色色标的参考位置*)
	wKSMatrixMark_Hword: WORD;
	wKSMatrixMark_Lword: WORD;

	iN: INT;
	aiError_and_Sts_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*读取的来自金刚/月光宝盒PRO的误差及状态*)
	aiError_and_Sts_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*读取的来自金刚/月光宝盒PRO的误差及状态*)
	iTemp: WORD;


(*deprecated@2026.5.28.172423/han.dp
	axFlag_Refresh_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差刷新标志*)
	axFlag_Refresh_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差刷新标志*)
	axFlag_Check_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差校验位*)
	axFlag_Check_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差校验位*)
	axFlag_PreRefresh_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	axFlag_PreRefresh_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
*)	afbKS_FB_PickOutFakePoint_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_PickOutFakePoint;(*误差飞点处理*)
	afbKS_FB_PickOutFakePoint_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_PickOutFakePoint;	
	afbKS_FB_AverageErr_Arc_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;(*误差平均处理*)
	afbKS_FB_AverageErr_Arc_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;	
	axFakePoint_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];
	axFakePoint_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];

	aiError_V_Res: ARRAY [1..MAX_UNIT_NUM] OF INT := [MAX_UNIT_NUM(0)];(*处理完成后的纵向误差列表*)
	aiError_H_Res: ARRAY [1..MAX_UNIT_NUM] OF INT := [MAX_UNIT_NUM(0)];(*处理完成后的横向误差列表*)
	abyIndex_V_Pre: ARRAY [1..MAX_UNIT_NUM] OF BYTE := [MAX_UNIT_NUM(0)];(*处理完成后的索引*)
	abyIndex_H_Pre: ARRAY [1..MAX_UNIT_NUM] OF BYTE := [MAX_UNIT_NUM(0)];(*处理完成后的索引*)

	iUnitNR: INT;
	iStationId: INT;
	dwOFST2: DWORD;
	
	iRtn: INT;
	stStProtocol_PDU_Up_Rd: StParam_PDU_Up;
	pstStCMD_F05_: POINTER TO StPdu_Up_05;
	pbyTemp: POINTER TO BYTE;
	wCHK_Up_Calc: WORD;
	dwCheckSumVal: DWORD;
(*	abyBuf_PduCmd_rcv: ARRAY [1..MAX_PDU_CMD_BYTES_UP] OF BYTE; (* 2021.12.4.163129/hdp/读取 *)*)
(*	xtest: BOOL;*)
	aiResult_VFollowpre_1stDerivate: ARRAY [1..MAX_UNIT_NUM] OF INT := [MAX_UNIT_NUM(0)];

	(*统一注释0916+alTime: ARRAY [1..10] OF LTIME;*)
	abyBuf_PduCmd_rcv_All: ARRAY [1..1000] OF BYTE;
	
	
	
	
	(*start___@2026.5.10.135832/han.dp
	视觉误差相关的补充变量*)
	adwErrMix_RdVision: ARRAY [1..MAX_UNIT_NUM] OF DWORD := [0];(*来自视觉的复合误差*)
	aiRtnMatrix: ARRAY [1..MAX_UNIT_NUM,1..2] OF INT := [0];(*处理误差解析的返回值矩阵*)
	aiErr_v_pure: ARRAY [1..MAX_UNIT_NUM] OF INT := [0];(*纵向实际误差/从金刚传来/未处理物理坐标系*)
	aiErr_h_pure: ARRAY [1..MAX_UNIT_NUM] OF INT := [0];(*横向实际误差/从金刚传来/未处理物理坐标系*)
(*	adwERR_VisionGave: ARRAY [1..MAX_UNIT_NUM] OF DWORD := [0];(*纵横向误差在一起*)*)

	axFlag_valid_v_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*纵向有效标志*)
	axFlag_update_v_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*纵向更新标志*)
	axFlag_update_v_rec: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*纵向上次更新标志*)
	axFlag_bitchk_v_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*纵向校验位*)

	axFlag_valid_h_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*横向有效标志*)
	axFlag_update_h_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*横向更新标志*)
	axFlag_update_h_rec: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*横向上次更新标志*)
	axFlag_bitchk_h_tmp: ARRAY [1..MAX_UNIT_NUM] OF BOOL := [MAX_UNIT_NUM(FALSE)];(*横向校验位*)

	pawErr_tmp: POINTER TO ARRAY [1..2] OF WORD := 0;
	(*___end@2026.5.10.135850*)

	
	stSystimeDelta,stSystimeStart,stSystimeEnd:SYSTIME;(*获取us时间差*)
	abyVisionErrIdx_V: ARRAY [1..MAX_UNIT_NUM] OF BYTE := [MAX_UNIT_NUM(0)];(*视觉误差索引-纵向*)
	abyVisionErrIdx_H: ARRAY [1..MAX_UNIT_NUM] OF BYTE := [MAX_UNIT_NUM(0)];(*视觉误差索引-横向*)
	
	xDoNothing: BOOL := FALSE;(*什么都不做*)
	xNeedRead_gLinkII_I_Err: BOOL:= FALSE;
	xNeedRead_gLinkII_II_Err: BOOL:= FALSE;
	iRtn_Rd_I: INT;
	iRtn_Rd_II: INT;
	aiError_V_I: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向误差列表*)
	aiError_H_I: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向误差列表*)
	abyIndex_V_I: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	abyIndex_H_I: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	aiError_V_II: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向误差列表*)
	aiError_H_II: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向误差列表*)
(*统一注释0916+	abyErrSts_II: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的纵横向误差状态*)*)
	abyIndex_V_II: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	abyIndex_H_II: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
(*统一注释0916+	axValid_V_II: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)*)
(*统一注释0916+	axValid_H_II: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)	*)
	abyErrSts: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的纵横向误差状态*)
	axValid_V: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	axValid_H: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*误差有效性*)
	aiError_V: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向误差列表*)
	aiError_H: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向误差列表*)
	abyIndex_V: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	abyIndex_H: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*处理完成后的索引*)
	xChange_GetErrMode: BOOL;
	(*统一注释0916+2026.4.11.150050+*)
	afbKS_FB_AverageErr_Arc_V_Display: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;(*误差平均处理@界面显示*)
	afbKS_FB_AverageErr_Arc_H_Display: ARRAY [1..MAX_UNIT_NUM] OF KS_FB_AverageErr_Arc;	
	
	aiError_V_Res_Display: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的纵向显示误差列表*)
	aiError_H_Res_Display: ARRAY [1..MAX_UNIT_NUM] OF INT;(*处理完成后的横向显示误差列表*)
	//新飞点剔除:每色组纵横各一个独立实例(总开关gc_xUseNewFlyRemove在GCL)|Yang.zj+用于新飞点检测 2026.10.27.105623
	afbKS_FlyRemove_V: ARRAY [1..MAX_UNIT_NUM] OF KS_FlyRemove;
	afbKS_FlyRemove_H: ARRAY [1..MAX_UNIT_NUM] OF KS_FlyRemove;
	aiError_V_Fly: ARRAY [1..MAX_UNIT_NUM] OF INT;(*剔除后送平均的纵向误差*)
	aiError_H_Fly: ARRAY [1..MAX_UNIT_NUM] OF INT;(*剔除后送平均的横向误差*)
	xFlyNewFrame_V: BOOL;(*本周期该色组纵向是否来了新帧(视觉源纵横索引独立变化,分开判定)*)
	xFlyNewFrame_H: BOOL;(*本周期该色组横向是否来了新帧*)
	xFlyReset: BOOL;(*该色组剔除器复位请求*)
	aiFlyMarkModePre: ARRAY [1..MAX_UNIT_NUM] OF INT;(*上次色标排列模式*)
	abyFlySignalPre: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*上次RGB信号通道*)
	axFlyHorEnPre: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*上次横向开关*)
	abyFlyGetErrModePre: ARRAY [1..MAX_UNIT_NUM] OF BYTE;(*上次误差源模式,月光宝盒/金刚切换时复位*)
	axFlyRollPre: ARRAY [1..MAX_UNIT_NUM] OF BOOL;(*上次压辊输出位(g_astStIOMap_Axis_FE[iN].o_xRel_Press,合压继电器原始输出),压下/抬起沿都触发剔除器复位|Yang.zj+ 2026.10.27.210459*)
	xFlyEn_Pre: BOOL;
END_VAR