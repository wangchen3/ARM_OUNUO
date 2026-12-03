(*==================== 复位:清零全部状态(工况切换时) ====================*)
IF i_xReset THEN
	iHistCnt:= 0;
	xStarted:= FALSE;
	rLatch:= 0.0;
	xLatchValid:= FALSE;
	rSigma:= 0.0;
	xSigmaValid:= FALSE;
	iConsec:= 0;
	iQuar:= 0;
	iHold:= 0;
	iJudgedCnt:= 0;
	iAllDevCnt:= 0;
	xOscOn:= FALSE;
	udiIdxNext:= 0;
	iQdqCnt:= 0;(*分辨率窗一并清空(工况切换)|Yang.zj 2026.10.27+*)
	xPvalValid:= FALSE;
	iCandCnt:= 0;(*候选链一并清空(工况切换)|Yang.zj 2026.10.28.223000*)
	rCandTStart:= 0.0;
END_IF

(*==================== 丢失帧:不喂模块,原样直通 ====================*)
IF i_xLost THEN
	iCandCnt:= 0;(*丢失打断候选链(不能跨越丢失确认趋势)|Yang.zj 2026.10.28.223000*)
	rCandTStart:= 0.0;
	o_iErrResult:= i_iErr;
	o_byJudge:= 6;(*丢失:没测到不算飞点,锁存不占位*)
	o_xFake:= FALSE;
	RETURN;
END_IF

(*==================== 非新帧周期:全部输出保持上一帧 ====================*)
IF NOT i_xErrValid THEN
	o_iErrResult:= o_iErrResult;
	o_byJudge:= o_byJudge;
	o_xFake:= o_xFake;
	RETURN;
END_IF

byJudge:= 1;(*好,默认*)
rX:= INT_TO_REAL(i_iErr);

udiIdx:= udiIdxNext;
udiIdxNext:= udiIdxNext + 1;

(*==================== 0.数据分辨率quantum:近16个非零相邻差分最小值 ====================*)
(*量化/整数数据上差分MAD可塌缩到0->门限约0,台阶式漂移被判飞点爬行;以分辨率兜底后
 *门限>=5x分辨率,台阶漂移交回趋势带原生跟随;取min对大差分(飞点)免疫,滑窗自适应;
 *连续噪声数据quantum约0不起作用|Yang.zj 2026.10.27+*)
IF xPvalValid AND (udiIdx = udiPidx + 1) THEN(*仅相邻帧的差分入分辨率,跨丢失段不作数*)
	rTmp:= ABS(rX - rPval);
	IF rTmp > 0.0 THEN
		IF iQdqCnt >= 16 THEN
			FOR i:= 0 TO 14 DO
				arQdq[i]:= arQdq[i+1];
			END_FOR
			iQdqCnt:= 15;
		END_IF
		arQdq[iQdqCnt]:= rTmp;
		iQdqCnt:= iQdqCnt + 1;
	END_IF
END_IF
rPval:= rX;
udiPidx:= udiIdx;
xPvalValid:= TRUE;
xQuantumValid:= (iQdqCnt >= 2);
IF xQuantumValid THEN
	rQuantum:= arQdq[0];
	FOR i:= 1 TO iQdqCnt-1 DO
		IF arQdq[i] < rQuantum THEN
			rQuantum:= arQdq[i];
		END_IF
	END_FOR
END_IF

(*==================== 启动期:前2帧无条件采信 ====================*)
IF NOT xStarted THEN
	(*--- 值进可信历史并刷新差分rSigma ---*)
	IF iHistCnt >= KS_FLY_NOISE_WIN THEN
		FOR i:= 0 TO KS_FLY_NOISE_WIN-2 DO
			arHistVal[i]:= arHistVal[i+1];
			auiHistIdx[i]:= auiHistIdx[i+1];
		END_FOR
		iHistCnt:= KS_FLY_NOISE_WIN - 1;
	END_IF
	arHistVal[iHistCnt]:= rX;
	auiHistIdx[iHistCnt]:= udiIdx;
	iHistCnt:= iHistCnt + 1;
	m:= iHistCnt - 1;
	IF m >= KS_FLY_DIFF_MIN THEN
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= arHistVal[i+1] - arHistVal[i];
		END_FOR
		rMed:= KS_FlyMedian(ADR(arDiff), m);
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= ABS(arDiff[i] - rMed);
		END_FOR
		rMed:= KS_FLY_MAD_C / KS_FLY_SQRT2 * KS_FlyMedian(ADR(arDiff), m);
		IF rMed > KS_FLY_EPS THEN
			rSigma:= rMed;
		ELSE
			rSigma:= KS_FLY_EPS;
		END_IF
		xSigmaValid:= TRUE;
	END_IF
	(*--- end push ---*)
	rLatch:= rX;
	xLatchValid:= TRUE;
	IF iHistCnt >= 2 THEN
		xStarted:= TRUE;
	END_IF
	o_iErrResult:= i_iErr;
	o_byJudge:= 0;(*首帧*)
	o_xFake:= FALSE;
	RETURN;
END_IF

(*==================== 1.趋势带参照,量出带外距离rD ====================*)
n:= KS_FLY_TRUST_WIN;
IF iHistCnt < n THEN
	n:= iHistCnt;
END_IF
IF n <= 1 THEN(*阶跃重建后的单点历史:带退化为该点*)
	rA:= arHistVal[iHistCnt-1];
	rB:= rA;
	fP:= rA;(*单点时外推P=该点,与Python _band一致(守卫>=3点时用不到)|Yang.zj 2026.10.27+*)
ELSIF KS_FLY_FLAT_BAND AND (n <= 2) THEN(*水平带|Yang.zj 2026.10.28.220000;点数限制n<=2:>=3点仍走Theil-Sen*)
	(*历史仅2点时带退化为水平中位(2点中位=均值),外推P同值不外推——
	 *依据:Theil-Sen的抗污染性来自"多对斜率取中位数",仅2点时只有1对斜率、零鲁棒性,
	 *而这两点常为阶跃重建点+观察帧(多为被尖峰串搅过的过渡值),污染斜率的外推会把带
	 *拉飞(实测张力数据:双尖峰骗过阶跃确认后,-12与-50两点定出-38/帧斜率把带拉到-88,
	 *使-109距带仅21被放行;调K/beta无效,属带位置问题);
	 *代价:真阶跃后快速连续漂移会先被拒1帧,由三点趋势确认接管(需同开KS_FLY_TREND_CONFIRM);
	 *置FALSE回退斜率带(2点即外推,老行为)*)
	fP:= (arHistVal[iHistCnt-2] + arHistVal[iHistCnt-1]) * 0.5;
	rA:= fP;
	rB:= fP;
ELSE
	iBase:= iHistCnt - n;
	m:= 0;
	FOR i:= iBase TO iHistCnt-1 DO
		FOR j:= i+1 TO iHistCnt-1 DO
			udiDt:= auiHistIdx[j] - auiHistIdx[i];(*帧号严格递增,dt>0*)
			IF udiDt > 0 THEN
				arSlope[m]:= (arHistVal[j] - arHistVal[i]) / UDINT_TO_REAL(udiDt);
				m:= m + 1;
			END_IF
		END_FOR
	END_FOR
	IF m > 0 THEN
		fV:= KS_FlyMedian(ADR(arSlope), m);
	ELSE
		fV:= 0.0;
	END_IF
	FOR i:= iBase TO iHistCnt-1 DO
		arExt[i-iBase]:= arHistVal[i] + fV * UDINT_TO_REAL(udiIdx - auiHistIdx[i]);
	END_FOR
	fP:= KS_FlyMedian(ADR(arExt), n);(*外推预测P*)
	FOR i:= iBase TO iHistCnt-1 DO
		arExt[i-iBase]:= arHistVal[i];
	END_FOR
	fL:= KS_FlyMedian(ADR(arExt), n);(*近期水平L*)
	IF fP < fL THEN
		rA:= fP;
		rB:= fL;
	ELSE
		rA:= fL;
		rB:= fP;
	END_IF
END_IF
rD:= 0.0;
IF rX < rA THEN
	rD:= rA - rX;
ELSIF rX > rB THEN
	rD:= rX - rB;
END_IF

(*==================== 2.振荡自愈 ====================*)
rRatio:= 0.0;
IF iJudgedCnt > 0 THEN
	iSum:= 0;
	FOR i:= 0 TO iJudgedCnt-1 DO
		iSum:= iSum + abyJudged[i];
	END_FOR
	rRatio:= INT_TO_REAL(iSum) / INT_TO_REAL(iJudgedCnt);
END_IF
IF iJudgedCnt >= KS_FLY_OSC_WIN THEN
	IF (NOT xOscOn) AND (rRatio > KS_FLY_OSC_IN) THEN
		xOscOn:= TRUE;
	ELSIF xOscOn AND (rRatio < KS_FLY_OSC_OUT) THEN
		xOscOn:= FALSE;
	END_IF
END_IF

(*==================== 3.确定rSigma与两道门槛 ====================*)
IF xSigmaValid THEN
	rS:= rSigma;
	IF rS < KS_FLY_EPS THEN
		rS:= KS_FLY_EPS;
	END_IF
ELSE
	m:= iHistCnt - 1;
	rTmp:= 0.0;
	IF m > 0 THEN
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= ABS(arHistVal[i+1] - arHistVal[i]);
		END_FOR
		rTmp:= KS_FlyMedian(ADR(arDiff), m);
	END_IF
	IF rTmp < KS_FLY_EPS THEN
		rTmp:= KS_FLY_EPS;
	END_IF
	rS:= KS_FLY_SIG_PROV * rTmp;
END_IF
IF xOscOn AND (iAllDevCnt >= 8) THEN
	FOR i:= 0 TO iAllDevCnt-1 DO
		arDev[i]:= arAllDev[i];
	END_FOR
	rTmp:= KS_FLY_MAD_C * KS_FlyMedian(ADR(arDev), iAllDevCnt);
	IF rTmp > rS THEN
		rS:= rTmp;
	END_IF
END_IF
(*2026.10.28+:q仍由有效输入差分计算,不预设q;外门槛倍数KS_FLY_QUANTUM_TOL,初始10。
 *不足2个非零差分时q无效,仍用噪声门槛。倍数不随工况复位,只清空原算法状态。*)
rTOut:= KS_FLY_K * rS;	(*外门槛=max(K*rS,KS_FLY_QUANTUM_TOL*rQuantum)*)
IF xQuantumValid THEN
	rTmp:= KS_FLY_QUANTUM_TOL * rQuantum;
	IF rTmp > rTOut THEN
		rTOut:= rTmp;
	END_IF
END_IF
rTRet:= KS_FLY_RET_FRAC * rTOut;	(*回归门槛使用实际外门槛的一半*)

(*==================== 3.5 三点连续趋势确认 ====================*)
(*候选链满2点且原状态机仍处候选/观察期,当前帧与候选帧号连续:用两点线性外推
 *P_c=2*x2-x1预测第三点,两次变化严格同向(零变化不算)且|残差|<=冻结门槛
 *min(链首T_start,当前T_out)时,三点实测直接重建可信历史,输出/锁存立即接管到
 *本帧原值,rSigma沿用——开机压辊/调整期真实误差快速连续变化不再被反复
 *"飞点-阶跃确认-观察失败"拦截(输出停在旧电平不跟);等值串(零变化)不满足
 *严格同向仍走原逻辑;开关置FALSE时本分支与候选缓存均不执行(=v1.4+水平带行为)
 *|Yang.zj 2026.10.28.223000*)
IF KS_FLY_TREND_CONFIRM AND (iCandCnt = 2) AND ((iConsec > 0) OR (iQuar > 0)) THEN
	IF (audiCandIdx[1] = audiCandIdx[0] + 1) AND (udiIdx = audiCandIdx[1] + 1) THEN
		rCandD1:= arCandVal[1] - arCandVal[0];
		rCandD2:= rX - arCandVal[1];
		IF ((rCandD1 > 0.0) AND (rCandD2 > 0.0)) OR ((rCandD1 < 0.0) AND (rCandD2 < 0.0)) THEN
			rPc:= 2.0 * arCandVal[1] - arCandVal[0];
			rTc:= rCandTStart;
			IF rTOut < rTc THEN
				rTc:= rTOut;
			END_IF
			IF ABS(rX - rPc) <= rTc THEN
				arHistVal[0]:= arCandVal[0];(*三点实测为新可信历史,σ沿用不清*)
				auiHistIdx[0]:= audiCandIdx[0];
				arHistVal[1]:= arCandVal[1];
				auiHistIdx[1]:= audiCandIdx[1];
				arHistVal[2]:= rX;
				auiHistIdx[2]:= udiIdx;
				iHistCnt:= 3;
				iConsec:= 0;
				iHold:= 0;
				iQuar:= 0;
				rLatch:= rX;(*锁存同步接管*)
				xLatchValid:= TRUE;
				rOut:= rX;(*输出=本帧原始真值*)
				byJudge:= 7;(*趋势确认*)
				iCandCnt:= 0;
				rCandTStart:= 0.0;
				(*本帧按好点计入振荡统计与全幅偏差(不走帧末公共记账,直接返回)*)
				IF iJudgedCnt >= KS_FLY_OSC_WIN THEN
					FOR i:= 0 TO KS_FLY_OSC_WIN-2 DO
						abyJudged[i]:= abyJudged[i+1];
					END_FOR
					iJudgedCnt:= KS_FLY_OSC_WIN - 1;
				END_IF
				abyJudged[iJudgedCnt]:= 0;
				iJudgedCnt:= iJudgedCnt + 1;
				IF iAllDevCnt >= 16 THEN
					FOR i:= 0 TO 14 DO
						arAllDev[i]:= arAllDev[i+1];
					END_FOR
					iAllDevCnt:= 15;
				END_IF
				arAllDev[iAllDevCnt]:= ABS(rX - (rA + rB) * 0.5);
				iAllDevCnt:= iAllDevCnt + 1;
				o_byJudge:= byJudge;
				o_xFake:= FALSE;
				o_iErrResult:= REAL_TO_INT(rOut);
				RETURN;
			END_IF
		END_IF
	END_IF
END_IF

(*==================== 4.判定状态机(按优先级) ====================*)
IF iQuar > 0 THEN
	(*观察期(刚确认过阶跃):过门进历史,输出有界接管但锁存不变;未过门撤销观察记1次强超门*)
	IF rD <= rTOut THEN
		iQuar:= iQuar - 1;
		(*--- push ---*)
		IF iHistCnt >= KS_FLY_NOISE_WIN THEN
			FOR i:= 0 TO KS_FLY_NOISE_WIN-2 DO
				arHistVal[i]:= arHistVal[i+1];
				auiHistIdx[i]:= auiHistIdx[i+1];
			END_FOR
			iHistCnt:= KS_FLY_NOISE_WIN - 1;
		END_IF
		arHistVal[iHistCnt]:= rX;
		auiHistIdx[iHistCnt]:= udiIdx;
		iHistCnt:= iHistCnt + 1;
		m:= iHistCnt - 1;
		IF m >= KS_FLY_DIFF_MIN THEN
			FOR i:= 0 TO m-1 DO
				arDiff[i]:= arHistVal[i+1] - arHistVal[i];
			END_FOR
			rMed:= KS_FlyMedian(ADR(arDiff), m);
			FOR i:= 0 TO m-1 DO
				arDiff[i]:= ABS(arDiff[i] - rMed);
			END_FOR
			rMed:= KS_FLY_MAD_C / KS_FLY_SQRT2 * KS_FlyMedian(ADR(arDiff), m);
			IF rMed > KS_FLY_EPS THEN
				rSigma:= rMed;
			ELSE
				rSigma:= KS_FLY_EPS;
			END_IF
			xSigmaValid:= TRUE;
		END_IF
		(*--- end push ---*)
		(*观察帧有界接管:输出=latch+clamp(x-latch,±T_out),保留第三帧优化逻辑。
		 *T_out为实际外门槛max(5*rS,beta*q),q有效时纳入量化容忍,beta初始10。
		 观察通过时,幅度<=T_out则全额跟上,否则向新电平移动T_out;
		 代价:宽度恰为3的等值串可能在观察帧泄漏,幅度封顶实际T_out;
		 锁存/历史/rSigma/防串机制不动,仅改输出;
		 *|Yang.zj 2026.10.28+*)
		rTake:= rTOut;
		IF (rX - rLatch) > rTake THEN
			rOut:= rLatch + rTake;
		ELSIF (rX - rLatch) < (-rTake) THEN
			rOut:= rLatch - rTake;
		ELSE
			rOut:= rX;
		END_IF
		byJudge:= 2;(*好(观察)*)
	ELSE
		iQuar:= 0;
		iConsec:= 1;
		rOut:= rLatch;(*观察失败一律锁存,不用P*)
		byJudge:= 3;(*飞点*)
	END_IF
ELSIF iConsec > 0 THEN
	(*候选期(已出现强异常):迟滞判回归/续强/暂缓*)
	IF rD <= rTRet THEN
		(*明确回到原趋势:此前强超门判定为飞点,本帧按好点*)
		IF iHistCnt >= KS_FLY_NOISE_WIN THEN
			FOR i:= 0 TO KS_FLY_NOISE_WIN-2 DO
				arHistVal[i]:= arHistVal[i+1];
				auiHistIdx[i]:= auiHistIdx[i+1];
			END_FOR
			iHistCnt:= KS_FLY_NOISE_WIN - 1;
		END_IF
		arHistVal[iHistCnt]:= rX;
		auiHistIdx[iHistCnt]:= udiIdx;
		iHistCnt:= iHistCnt + 1;
		m:= iHistCnt - 1;
		IF m >= KS_FLY_DIFF_MIN THEN
			FOR i:= 0 TO m-1 DO
				arDiff[i]:= arHistVal[i+1] - arHistVal[i];
			END_FOR
			rMed:= KS_FlyMedian(ADR(arDiff), m);
			FOR i:= 0 TO m-1 DO
				arDiff[i]:= ABS(arDiff[i] - rMed);
			END_FOR
			rMed:= KS_FLY_MAD_C / KS_FLY_SQRT2 * KS_FlyMedian(ADR(arDiff), m);
			IF rMed > KS_FLY_EPS THEN
				rSigma:= rMed;
			ELSE
				rSigma:= KS_FLY_EPS;
			END_IF
			xSigmaValid:= TRUE;
		END_IF
		rLatch:= rX;
		xLatchValid:= TRUE;
		iConsec:= 0;
		iHold:= 0;
		rOut:= rX;
	ELSIF rD > rTOut THEN
		iHold:= 0;
		iConsec:= iConsec + 1;
		IF iConsec >= KS_FLY_STEP_CONFIRM THEN
			(*连续强超门满确认帧数->确认阶跃:历史重建为新电平单点,锁存不动,rSigma沿用*)
			arHistVal[0]:= rX;
			auiHistIdx[0]:= udiIdx;
			iHistCnt:= 1;
			iConsec:= 0;
			iQuar:= KS_FLY_QUAR_N;
			rOut:= rLatch;
			byJudge:= 5;(*阶跃*)
		ELSE
			(*替换值:账本>=3点且非振荡模式用趋势外推fP(斜坡上比锁存新鲜)并同步刷锁存,否则退回锁存|Yang.zj 2026.10.27+*)
			IF (iHistCnt >= 3) AND (NOT xOscOn) THEN
				rOut:= fP;
				rLatch:= fP;(*刷锁存:后续阶跃确认/观察帧沿同一条趋势线输出,消除台阶*)
			ELSE
				rOut:= rLatch;
			END_IF
			byJudge:= 3;(*飞点*)
		END_IF
	ELSE
		(*迟滞带内:暂缓不等于判死;连续暂缓满KS_FLY_HOLD_MAX帧按正常值吸收*)
		iHold:= iHold + 1;
		IF iHold >= KS_FLY_HOLD_MAX THEN
			IF iHistCnt >= KS_FLY_NOISE_WIN THEN
				FOR i:= 0 TO KS_FLY_NOISE_WIN-2 DO
					arHistVal[i]:= arHistVal[i+1];
					auiHistIdx[i]:= auiHistIdx[i+1];
				END_FOR
				iHistCnt:= KS_FLY_NOISE_WIN - 1;
			END_IF
			arHistVal[iHistCnt]:= rX;
			auiHistIdx[iHistCnt]:= udiIdx;
			iHistCnt:= iHistCnt + 1;
			m:= iHistCnt - 1;
			IF m >= KS_FLY_DIFF_MIN THEN
				FOR i:= 0 TO m-1 DO
					arDiff[i]:= arHistVal[i+1] - arHistVal[i];
				END_FOR
				rMed:= KS_FlyMedian(ADR(arDiff), m);
				FOR i:= 0 TO m-1 DO
					arDiff[i]:= ABS(arDiff[i] - rMed);
				END_FOR
				rMed:= KS_FLY_MAD_C / KS_FLY_SQRT2 * KS_FlyMedian(ADR(arDiff), m);
				IF rMed > KS_FLY_EPS THEN
					rSigma:= rMed;
				ELSE
					rSigma:= KS_FLY_EPS;
				END_IF
				xSigmaValid:= TRUE;
			END_IF
			rLatch:= rX;
			xLatchValid:= TRUE;
			iConsec:= 0;
			iHold:= 0;
			rOut:= rX;
		ELSE
			(*替换值:账本>=3点且非振荡模式用趋势外推fP并同步刷锁存,否则退回锁存|Yang.zj 2026.10.27+*)
			IF (iHistCnt >= 3) AND (NOT xOscOn) THEN
				rOut:= fP;
				rLatch:= fP;
			ELSE
				rOut:= rLatch;
			END_IF
			byJudge:= 4;(*暂缓*)
		END_IF
	END_IF
ELSIF rD <= rTOut THEN
	(*正常态:带内即好,原值输出*)
	IF iHistCnt >= KS_FLY_NOISE_WIN THEN
		FOR i:= 0 TO KS_FLY_NOISE_WIN-2 DO
			arHistVal[i]:= arHistVal[i+1];
			auiHistIdx[i]:= auiHistIdx[i+1];
		END_FOR
		iHistCnt:= KS_FLY_NOISE_WIN - 1;
	END_IF
	arHistVal[iHistCnt]:= rX;
	auiHistIdx[iHistCnt]:= udiIdx;
	iHistCnt:= iHistCnt + 1;
	m:= iHistCnt - 1;
	IF m >= KS_FLY_DIFF_MIN THEN
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= arHistVal[i+1] - arHistVal[i];
		END_FOR
		rMed:= KS_FlyMedian(ADR(arDiff), m);
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= ABS(arDiff[i] - rMed);
		END_FOR
		rMed:= KS_FLY_MAD_C / KS_FLY_SQRT2 * KS_FlyMedian(ADR(arDiff), m);
		IF rMed > KS_FLY_EPS THEN
			rSigma:= rMed;
		ELSE
			rSigma:= KS_FLY_EPS;
		END_IF
		xSigmaValid:= TRUE;
	END_IF
	rLatch:= rX;
	xLatchValid:= TRUE;
	iConsec:= 0;
	iHold:= 0;
	rOut:= rX;
ELSE
	(*记1次强超门(下一帧来对质)*)
	iConsec:= 1;
	(*替换值:账本>=3点且非振荡模式用趋势外推fP并同步刷锁存,否则退回锁存|Yang.zj 2026.10.27+*)
	IF (iHistCnt >= 3) AND (NOT xOscOn) THEN
		rOut:= fP;
		rLatch:= fP;
	ELSE
		rOut:= rLatch;
	END_IF
	byJudge:= 3;(*飞点*)
END_IF

(*==================== 5.帧末记账(供振荡检测) ====================*)
IF iJudgedCnt >= KS_FLY_OSC_WIN THEN
	FOR i:= 0 TO KS_FLY_OSC_WIN-2 DO
		abyJudged[i]:= abyJudged[i+1];
	END_FOR
	iJudgedCnt:= KS_FLY_OSC_WIN - 1;
END_IF
IF (byJudge <> 1) AND (byJudge <> 2) THEN
	abyJudged[iJudgedCnt]:= 1;
ELSE
	abyJudged[iJudgedCnt]:= 0;
END_IF
iJudgedCnt:= iJudgedCnt + 1;

IF iAllDevCnt >= 16 THEN
	FOR i:= 0 TO 14 DO
		arAllDev[i]:= arAllDev[i+1];
	END_FOR
	iAllDevCnt:= 15;
END_IF
arAllDev[iAllDevCnt]:= ABS(rX - (rA + rB) * 0.5);
iAllDevCnt:= iAllDevCnt + 1;

(*==================== 6.候选链缓存维护(三点趋势确认用) ====================*)
(*飞点/暂缓/阶跃帧的原始输入进缓存(<=2点,滑窗丢最旧但链首冻结门槛T_start不随新
 *候选放宽);好/观察通过/回归/暂缓吸收/趋势确认清空;丢失帧在入口处打断;
 *开关置FALSE时缓存不维护不使用(=v1.4+水平带行为)|Yang.zj 2026.10.28.223000*)
IF KS_FLY_TREND_CONFIRM THEN
	IF (byJudge = 3) OR (byJudge = 4) OR (byJudge = 5) THEN
		IF iCandCnt = 0 THEN
			rCandTStart:= rTOut;(*缓存由空变非空:冻结此刻实际外门槛为链首T_start*)
		END_IF
		IF iCandCnt >= 2 THEN
			arCandVal[0]:= arCandVal[1];
			audiCandIdx[0]:= audiCandIdx[1];
			iCandCnt:= 1;
		END_IF
		arCandVal[iCandCnt]:= rX;
		audiCandIdx[iCandCnt]:= udiIdx;
		iCandCnt:= iCandCnt + 1;
	ELSE
		iCandCnt:= 0;
		rCandTStart:= 0.0;
	END_IF
END_IF

(*==================== 输出(四舍五入到丝) ====================*)
o_byJudge:= byJudge;
o_xFake:= (byJudge = 3) OR (byJudge = 4);
o_iErrResult:= REAL_TO_INT(rOut);