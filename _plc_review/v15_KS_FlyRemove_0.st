FUNCTION_BLOCK KS_FlyRemove
VAR_INPUT
	i_iErr			: INT;	(*原始误差|丝*)
	i_xErrValid		: BOOL;	(*TRUE=本帧为有效新帧(喂入剔除);FALSE=不喂*)
	i_xLost			: BOOL;	(*TRUE=本帧为丢失帧(原样上报-32768,不算飞点)*)
	i_xReset		: BOOL;	(*TRUE=复位全部状态(工况切换时给一拍)*)
END_VAR
VAR_OUTPUT
	o_iErrResult	: INT;	(*剔除后输出:好/趋势确认=原值,飞点/暂缓=锁存值,丢失=原值原样*)
	o_byJudge		: BYTE;	(*0首帧 1好 2好(观察) 3飞点 4暂缓 5阶跃 6丢失 7趋势确认*)
	o_xFake			: BOOL;	(*本帧输出被替换(飞点/暂缓)=TRUE;阶跃/丢失/好/趋势确认=FALSE*)
END_VAR
VAR
	KS_FLY_TRUST_WIN	: INT	:= 9;	(*趋势窗:Theil-Sen用最近N个可信点*)
	KS_FLY_NOISE_WIN	: INT	:= 31;	(*噪声窗:差分rSigma用最近N个可信值*)
	KS_FLY_DIFF_MIN		: INT	:= 8;	(*差分数不足N不用MAD(防越剔越紧螺旋)*)
	KS_FLY_SIG_PROV		: REAL	:= 2.0;	(*暖机rSigma倍数(尺度自举,量纲无关)*)
	KS_FLY_K			: REAL	:= 5.0;	(*噪声门槛倍数:K*rS*)
	KS_FLY_QUANTUM_TOL	: REAL	:= 10.0;	(*量化容忍倍数beta:初始10;0关闭该下限|2026.10.28+*)
	KS_FLY_FLAT_BAND	: BOOL	:= TRUE;	(*水平带开关:历史<=2点时带退化为水平中位(修两点污染斜率外推漏飞点,实测-109);置FALSE在线回退斜率带|Yang.zj 2026.10.28.220000*)
	KS_FLY_TREND_CONFIRM: BOOL	:= TRUE;	(*三点趋势确认开关:候选链2点+当前帧严格同向连续且残差<=冻结门槛时,三点实测重建历史,输出/锁存接管到本帧原值(开机压辊/调整期快速跟随);置FALSE在线回退(=v1.4+水平带)|Yang.zj 2026.10.28.223000*)
	KS_FLY_RET_FRAC		: REAL	:= 0.5;	(*回归门槛=该比例*实际外门槛max(K*rS,beta*q)*)
	KS_FLY_STEP_CONFIRM	: INT	:= 2;	(*阶跃确认:连续强超门满N帧判阶跃*)
	KS_FLY_QUAR_N		: INT	:= 1;	(*阶跃确认后的观察帧数*)
	KS_FLY_HOLD_MAX		: INT	:= 3;	(*迟滞带内暂缓上限(暂缓不等于剔除)*)
	KS_FLY_OSC_WIN		: INT	:= 64;	(*振荡自愈:统计近N帧判非好占比*)
	KS_FLY_OSC_IN		: REAL	:= 0.25;	(*振荡模式进入门限*)
	KS_FLY_OSC_OUT		: REAL	:= 0.10;	(*振荡模式退出门限*)
	KS_FLY_MAD_C		: REAL	:= 1.4826;		(*MAD->正态标准差一致性系数*)
	KS_FLY_SQRT2		: REAL	:= 1.414213562;	(*根2:Var(差分)=2*rSigma^2的归一*)
	KS_FLY_EPS			: REAL	:= 1.0E-12;		(*rSigma=0保护*)
	(*状态:逐项对应C版KsFlyRemover结构体*)
	arHistVal	: ARRAY[0..30] OF REAL;		(*可信历史值:只有真实测量进*)
	auiHistIdx	: ARRAY[0..30] OF UDINT;	(*各历史点帧号(内部稠密计数,严格递增)*)
	iHistCnt	: INT;						(*历史点数(<=31)*)
	xStarted	: BOOL;						(*启动态:前2帧无条件采信;阶跃重建不回退此标志*)
	rLatch		: REAL;						(*锁存:最近好值,飞点替换用它;只被好帧更新*)
	xLatchValid	: BOOL;
	rSigma		: REAL;						(*差分MAD的rSigma估计*)
	xSigmaValid	: BOOL;						(*未估出时用暖机rSigma;阶跃只换电平不换噪声*)
	iConsec		: INT;						(*连续强超门计数(阶跃确认用)*)
	iQuar		: INT;						(*阶跃确认后的观察帧余数*)
	iHold		: INT;						(*候选期暂缓计数*)
	abyJudged	: ARRAY[0..63] OF BYTE;		(*近64帧是否判非好(振荡自愈检测用)*)
	iJudgedCnt	: INT;
	arAllDev	: ARRAY[0..15] OF REAL;		(*近16帧|新值-带中心|(含被拒帧,振荡模式估幅用)*)
	iAllDevCnt	: INT;
	xOscOn		: BOOL;						(*振荡模式开关(生效时门放宽到全幅MAD)*)
	udiIdxNext	: UDINT;					(*下一帧帧号(丢失帧不占号)*)
	(*三点趋势确认状态|Yang.zj 2026.10.28.223000*)
	arCandVal	: ARRAY[0..1] OF REAL;		(*候选链原始点缓存(<=2点,只收飞点/暂缓/阶跃帧的原始输入)*)
	audiCandIdx	: ARRAY[0..1] OF UDINT;	(*候选链各点帧号(三点须帧号连续)*)
	iCandCnt	: INT;						(*候选链点数0~2*)
	rCandTStart	: REAL;						(*链首冻结门槛T_start=缓存由空变非空时的实际外门槛(滑窗不重置)*)
	(*中位数运算暂存区*)
	arSlope		: ARRAY[0..35] OF REAL;		(*Theil-Sen两两斜率(9点36对)*)
	arExt		: ARRAY[0..8] OF REAL;		(*趋势带:外推值/水平值的中位数暂存*)
	arDiff		: ARRAY[0..29] OF REAL;		(*可信历史相邻差分(<=30个)*)
	arDev		: ARRAY[0..15] OF REAL;		(*全幅偏差中位数暂存(振荡模式)*)
	(*工作变量*)
	rX			: REAL;
	rOut		: REAL;
	rA			: REAL;
	rB			: REAL;
	rD			: REAL;
	rS			: REAL;
	rTOut		: REAL;
	rTRet		: REAL;
	rRatio		: REAL;
	rTmp		: REAL;
	rMed		: REAL;
	fV			: REAL;
	fP			: REAL;
	fL			: REAL;
	i			: INT;
	j			: INT;
	n			: INT;
	m			: INT;
	iSum		: INT;
	udiIdx		: UDINT;
	udiDt		: UDINT;
	iBase		: INT;
	byJudge		: BYTE;
	(*为了加 Quantum 去处理稳态的小范围波动不报飞点*)
	arQdq		: ARRAY[0..15] OF REAL;		(*近16个非零相邻差分,数据分辨率quantum用|Yang.zj 2026.10.27+*)
	iQdqCnt		: INT;
	rPval		: REAL;						(*上一有效输入值(含被拒帧,算分辨率用)*)
	xPvalValid	: BOOL;
	udiPidx		: UDINT;					(*上一有效输入帧号(跨丢失段的差分不入分辨率)*)
	rQuantum	: REAL;						(*数据分辨率=近16个非零相邻差分最小值(需>=2个样本)*)
	xQuantumValid	: BOOL;
	rTake: REAL;	(*观察帧有界接管幅度|Yang.zj 2026.10.28+*)
	rCandD1		: REAL;	(*候选链相邻变化量x2-x1|Yang.zj 2026.10.28.223000*)
	rCandD2		: REAL;	(*当前帧相对第二候选的变化量x3-x2|Yang.zj 2026.10.28.223000*)
	rPc			: REAL;	(*候选链线性外推预测P_c=2*x2-x1|Yang.zj 2026.10.28.223000*)
	rTc			: REAL;	(*冻结候选门槛=min(链首T_start,当前T_out)|Yang.zj 2026.10.28.223000*)
END_VAR