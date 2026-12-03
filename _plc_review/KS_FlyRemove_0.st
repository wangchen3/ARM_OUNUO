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
END_IF

(*==================== 丢失帧:不喂模块,原样直通 ====================*)
IF i_xLost THEN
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

(*==================== 启动期:前2帧无条件采信 ====================*)
IF NOT xStarted THEN
	udiIdx:= udiIdxNext;
	udiIdxNext:= udiIdxNext + 1;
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

udiIdx:= udiIdxNext;
udiIdxNext:= udiIdxNext + 1;

(*==================== 1.趋势带参照,量出带外距离rD ====================*)
n:= KS_FLY_TRUST_WIN;
IF iHistCnt < n THEN
	n:= iHistCnt;
END_IF
IF n <= 1 THEN(*阶跃重建后的单点历史:带退化为该点*)
	rA:= arHistVal[iHistCnt-1];
	rB:= rA;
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
ELSE
	m:= iHistCnt - 1;
	rTmp:= 0.0;
	IF m > 0 THEN
		FOR i:= 0 TO m-1 DO
			arDiff[i]:= ABS(arHistVal[i+1] - arHistVal[i]);
		END_FOR
		rTmp:= KS_FlyMedian(ADR(arDiff), m);
	END_IF
	IF rTmp > KS_FLY_EPS THEN
		rS:= KS_FLY_SIG_PROV * rTmp;
	ELSE
		rS:= KS_FLY_SIG_PROV * KS_FLY_EPS;
	END_IF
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
rTOut:= KS_FLY_K * rS;						(*外门槛*)
rTRet:= KS_FLY_RET_FRAC * KS_FLY_K * rS;	(*回归门槛*)

(*==================== 4.判定状态机(按优先级) ====================*)
IF iQuar > 0 THEN
	(*观察期(刚确认过阶跃):过门进历史但输出/锁存仍是旧电平;未过门撤销观察记1次强超门*)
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
		rOut:= rLatch;
		byJudge:= 2;(*好(观察)*)
	ELSE
		iQuar:= 0;
		iConsec:= 1;
		rOut:= rLatch;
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
			rOut:= rLatch;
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
			rOut:= rLatch;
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
	(*记1次强超门(下一帧来对质),本帧输出锁存*)
	iConsec:= 1;
	rOut:= rLatch;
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

(*==================== 输出(四舍五入到丝) ====================*)
o_byJudge:= byJudge;
o_xFake:= (byJudge = 3) OR (byJudge = 4);
IF rOut >= 0.0 THEN
	o_iErrResult:= REAL_TO_INT(rOut + 0.5);
ELSE
	o_iErrResult:= REAL_TO_INT(rOut - 0.5);
END_IF