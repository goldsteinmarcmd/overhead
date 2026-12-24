import Foundation

/// SGP4/SDP4 orbit propagation (Vallado's 2006 revision, WGS-72, improved mode).
///
/// Follows satellite.js 5.0 (MIT) step for step, so the app and the website put
/// a satellite in the same place. `SGP4Tests` compares the two.
struct SGP4: Sendable {
    struct State: Sendable {
        /// Kilometres, true-equator mean-equinox frame.
        var position: SIMD3<Double>
        /// Kilometres per second, same frame.
        var velocity: SIMD3<Double>
    }

    struct Elements: Sendable {
        var epochJD: Double
        var bstar: Double
        /// Degrees.
        var inclination, raan: Double
        var eccentricity: Double
        /// Degrees.
        var argPerigee, meanAnomaly: Double
        /// Revolutions per day.
        var meanMotion: Double
    }

    private enum K {
        static let twoPi = 2 * Double.pi
        static let deg = Double.pi / 180
        static let x2o3 = 2.0 / 3.0
        static let earthRadius = 6378.135
        static let xke = 60 / (earthRadius * earthRadius * earthRadius / 398600.8).squareRoot()
        static let kmPerSec = earthRadius * xke / 60
        static let j2 = 0.001082616
        static let j3 = -0.00000253881
        static let j4 = -0.00000165597
        static let j3oj2 = j3 / j2
        static let rptim = 4.37526908801129966e-3
    }

    let epochJD: Double
    /// Minutes per revolution, from the recorded mean motion.
    let periodMinutes: Double

    private let bstar, ecco, argpo, inclo, mo, nodeo: Double
    private let no, gsto: Double
    private let isSimple, isDeep: Bool

    private let con41, x1mth2, x7thm1: Double
    private let cc1, cc4, cc5, d2, d3, d4, delmo, eta, sinmao: Double
    private let argpdot, mdot, nodedot, omgcof, xmcof, nodecf: Double
    private let t2cof, t3cof, t4cof, t5cof, xlcof, aycof: Double
    private var deep = Deep()

    /// Lunar, solar and resonance terms, used when the period is 225 minutes or more.
    private struct Deep: Sendable {
        var irez = 0
        var e3 = 0.0, ee2 = 0.0
        var se2 = 0.0, se3 = 0.0, sgh2 = 0.0, sgh3 = 0.0, sgh4 = 0.0, sh2 = 0.0, sh3 = 0.0
        var si2 = 0.0, si3 = 0.0, sl2 = 0.0, sl3 = 0.0, sl4 = 0.0
        var xgh2 = 0.0, xgh3 = 0.0, xgh4 = 0.0, xh2 = 0.0, xh3 = 0.0
        var xi2 = 0.0, xi3 = 0.0, xl2 = 0.0, xl3 = 0.0, xl4 = 0.0
        var zmol = 0.0, zmos = 0.0
        var dedt = 0.0, didt = 0.0, dmdt = 0.0, dnodt = 0.0, domdt = 0.0
        var d2201 = 0.0, d2211 = 0.0, d3210 = 0.0, d3222 = 0.0, d4410 = 0.0, d4422 = 0.0
        var d5220 = 0.0, d5232 = 0.0, d5421 = 0.0, d5433 = 0.0
        var del1 = 0.0, del2 = 0.0, del3 = 0.0
        var xfact = 0.0, xlamo = 0.0
    }

    init(_ el: Elements) {
        epochJD = el.epochJD
        periodMinutes = 1440 / el.meanMotion
        bstar = el.bstar
        ecco = el.eccentricity
        inclo = el.inclination * K.deg
        nodeo = el.raan * K.deg
        argpo = el.argPerigee * K.deg
        mo = el.meanAnomaly * K.deg
        let noKozai = el.meanMotion / (1440 / K.twoPi)

        // --- initl: recover the original mean motion
        let eccsq = ecco * ecco
        let omeosq = 1 - eccsq
        let rteosq = omeosq.squareRoot()
        let cosio = cos(inclo), sinio = sin(inclo)
        let cosio2 = cosio * cosio
        let ak = pow(K.xke / noKozai, K.x2o3)
        let dd1 = 0.75 * K.j2 * (3 * cosio2 - 1) / (rteosq * omeosq)
        var del = dd1 / (ak * ak)
        let adel = ak * (1 - del * del - del * (1.0 / 3.0 + 134 * del * del / 81))
        del = dd1 / (adel * adel)
        let n = noKozai / (1 + del)
        no = n
        let ao = pow(K.xke / n, K.x2o3)
        let po = ao * omeosq
        let con42 = 1 - 5 * cosio2
        let c41 = -con42 - cosio2 - cosio2
        con41 = c41
        let posq = po * po
        let rp = ao * (1 - ecco)
        gsto = Sidereal.gmst(julianDate: el.epochJD)

        // --- atmospheric drag terms
        var simple = rp < 220 / K.earthRadius + 1
        var sfour = 78 / K.earthRadius + 1
        var qzms24 = pow((120 - 78) / K.earthRadius, 4)
        let perigee = (rp - 1) * K.earthRadius
        if perigee < 156 {
            sfour = perigee < 98 ? 20 : perigee - 78
            qzms24 = pow((120 - sfour) / K.earthRadius, 4)
            sfour = sfour / K.earthRadius + 1
        }
        let pinvsq = 1 / posq
        let tsi = 1 / (ao - sfour)
        let et = ao * ecco * tsi
        eta = et
        let etasq = et * et
        let eeta = ecco * et
        let psisq = abs(1 - etasq)
        let coef = qzms24 * pow(tsi, 4)
        let coef1 = coef / pow(psisq, 3.5)
        let cc2 = coef1 * n * (ao * (1 + 1.5 * etasq + eeta * (4 + etasq))
            + 0.375 * K.j2 * tsi / psisq * c41 * (8 + 3 * etasq * (8 + etasq)))
        let c1 = bstar * cc2
        cc1 = c1
        let cc3 = ecco > 1e-4 ? -2 * coef * tsi * K.j3oj2 * n * sinio / ecco : 0
        let x1m = 1 - cosio2
        x1mth2 = x1m
        let cc4Inner = -3 * c41 * (1 - 2 * eeta + etasq * (1.5 - 0.5 * eeta))
            + 0.75 * x1m * (2 * etasq - eeta * (1 + etasq)) * cos(2 * argpo)
        cc4 = 2 * n * coef1 * ao * omeosq
            * (et * (2 + 0.5 * etasq) + ecco * (0.5 + 2 * etasq) - K.j2 * tsi / (ao * psisq) * cc4Inner)
        cc5 = 2 * coef1 * ao * omeosq * (1 + 2.75 * (etasq + eeta) + eeta * etasq)

        // --- secular rates
        let cosio4 = cosio2 * cosio2
        let temp1 = 1.5 * K.j2 * pinvsq * n
        let temp2 = 0.5 * temp1 * K.j2 * pinvsq
        let temp3 = -0.46875 * K.j4 * pinvsq * pinvsq * n
        let md = n + 0.5 * temp1 * rteosq * c41 + 0.0625 * temp2 * rteosq * (13 - 78 * cosio2 + 137 * cosio4)
        mdot = md
        let ad = -0.5 * temp1 * con42 + 0.0625 * temp2 * (7 - 114 * cosio2 + 395 * cosio4)
            + temp3 * (3 - 36 * cosio2 + 49 * cosio4)
        argpdot = ad
        let xhdot1 = -temp1 * cosio
        let nd = xhdot1 + (0.5 * temp2 * (4 - 19 * cosio2) + 2 * temp3 * (3 - 7 * cosio2)) * cosio
        nodedot = nd
        omgcof = bstar * cc3 * cos(argpo)
        xmcof = ecco > 1e-4 ? -K.x2o3 * coef * bstar / eeta : 0
        nodecf = 3.5 * omeosq * xhdot1 * c1
        t2cof = 1.5 * c1
        xlcof = Self.xlcof(sinip: sinio, cosip: cosio)
        aycof = -0.5 * K.j3oj2 * sinio
        delmo = pow(1 + et * cos(mo), 3)
        sinmao = sin(mo)
        x7thm1 = 7 * cosio2 - 1

        isDeep = K.twoPi / n >= 225
        if isDeep { simple = true }
        isSimple = simple

        if simple {
            (d2, d3, d4, t3cof, t4cof, t5cof) = (0, 0, 0, 0, 0, 0)
        } else {
            let cc1sq = c1 * c1
            let dd2 = 4 * ao * tsi * cc1sq
            let temp = dd2 * tsi * c1 / 3
            let dd3 = (17 * ao + sfour) * temp
            let dd4 = 0.5 * temp * ao * tsi * (221 * ao + 31 * sfour) * c1
            d2 = dd2
            d3 = dd3
            d4 = dd4
            t3cof = dd2 + 2 * cc1sq
            t4cof = 0.25 * (3 * dd3 + c1 * (12 * dd2 + 10 * cc1sq))
            t5cof = 0.2 * (3 * dd4 + 12 * c1 * dd3 + 6 * dd2 * dd2 + 15 * cc1sq * (2 * dd2 + cc1sq))
        }

        if isDeep {
            deep = Self.makeDeep(
                epoch1950: el.epochJD - 2433281.5, ecco: ecco, argpo: argpo, inclo: inclo, nodeo: nodeo,
                mo: mo, no: n, gsto: gsto, mdot: md, nodedot: nd, xpidot: ad + nd, eccsq: eccsq)
        }
    }

    private static func xlcof(sinip: Double, cosip: Double) -> Double {
        let divisor = abs(cosip + 1) > 1.5e-12 ? 1 + cosip : 1.5e-12
        return -0.25 * K.j3oj2 * sinip * (3 + 5 * cosip) / divisor
    }

    // MARK: - Propagation

    func state(at date: Date) -> State? {
        state(minutesSinceEpoch: (date.julianDate - epochJD) * 1440)
    }

    /// `nil` once the model says the orbit has decayed or no longer makes sense.
    func state(minutesSinceEpoch t: Double) -> State? {
        // --- secular gravity and drag
        let xmdf = mo + mdot * t
        let argpdf = argpo + argpdot * t
        let nodedf = nodeo + nodedot * t
        var argpm = argpdf
        var mm = xmdf
        let t2 = t * t
        var nodem = nodedf + nodecf * t2
        var tempa = 1 - cc1 * t
        var tempe = bstar * cc4 * t
        var templ = t2cof * t2

        if !isSimple {
            let delomg = omgcof * t
            let delm = xmcof * (pow(1 + eta * cos(xmdf), 3) - delmo)
            let temp = delomg + delm
            mm = xmdf + temp
            argpm = argpdf - temp
            let t3 = t2 * t
            let t4 = t3 * t
            tempa = tempa - d2 * t2 - d3 * t3 - d4 * t4
            tempe += bstar * cc5 * (sin(mm) - sinmao)
            templ = templ + t3cof * t3 + t4 * (t4cof + t * t5cof)
        }

        var nm = no
        var em = ecco
        var inclm = inclo
        if isDeep {
            applyResonance(t, em: &em, argpm: &argpm, inclm: &inclm, mm: &mm, nodem: &nodem, nm: &nm)
        }
        guard nm > 0 else { return nil }

        let am = pow(K.xke / nm, K.x2o3) * tempa * tempa
        nm = K.xke / pow(am, 1.5)
        em -= tempe
        guard em < 1, em >= -0.001 else { return nil }
        em = max(em, 1e-6)

        mm += no * templ
        var xlm = mm + argpm + nodem
        nodem = nodem.truncatingRemainder(dividingBy: K.twoPi)
        argpm = argpm.truncatingRemainder(dividingBy: K.twoPi)
        xlm = xlm.truncatingRemainder(dividingBy: K.twoPi)
        mm = (xlm - argpm - nodem).truncatingRemainder(dividingBy: K.twoPi)

        // --- lunar and solar periodics
        var ep = em, xincp = inclm, argpp = argpm, nodep = nodem, mp = mm
        var sinip = sin(inclm), cosip = cos(inclm)
        var ay = aycof, xlc = xlcof
        if isDeep {
            applyPeriodics(t, ep: &ep, inclp: &xincp, nodep: &nodep, argpp: &argpp, mp: &mp)
            if xincp < 0 {
                xincp = -xincp
                nodep += .pi
                argpp -= .pi
            }
            guard ep >= 0, ep <= 1 else { return nil }
            sinip = sin(xincp)
            cosip = cos(xincp)
            ay = -0.5 * K.j3oj2 * sinip
            xlc = Self.xlcof(sinip: sinip, cosip: cosip)
        }

        // --- long-period periodics, then Kepler's equation
        let axnl = ep * cos(argpp)
        var temp = 1 / (am * (1 - ep * ep))
        let aynl = ep * sin(argpp) + temp * ay
        let xl = mp + argpp + nodep + temp * xlc * axnl
        let u = (xl - nodep).truncatingRemainder(dividingBy: K.twoPi)
        var eo1 = u
        var step = 9999.9
        var sineo1 = 0.0, coseo1 = 0.0
        var tries = 1
        while abs(step) >= 1e-12, tries <= 10 {
            sineo1 = sin(eo1)
            coseo1 = cos(eo1)
            step = (u - aynl * coseo1 + axnl * sineo1 - eo1) / (1 - coseo1 * axnl - sineo1 * aynl)
            step = min(max(step, -0.95), 0.95)
            eo1 += step
            tries += 1
        }

        // --- short-period periodics
        let ecose = axnl * coseo1 + aynl * sineo1
        let esine = axnl * sineo1 - aynl * coseo1
        let el2 = axnl * axnl + aynl * aynl
        let pl = am * (1 - el2)
        guard pl >= 0 else { return nil }
        let rl = am * (1 - ecose)
        let rdotl = am.squareRoot() * esine / rl
        let rvdotl = pl.squareRoot() / rl
        let betal = (1 - el2).squareRoot()
        temp = esine / (1 + betal)
        let sinu = am / rl * (sineo1 - aynl - axnl * temp)
        let cosu = am / rl * (coseo1 - axnl + aynl * temp)
        var su = atan2(sinu, cosu)
        let sin2u = (cosu + cosu) * sinu
        let cos2u = 1 - 2 * sinu * sinu
        temp = 1 / pl
        let temp1 = 0.5 * K.j2 * temp
        let temp2 = temp1 * temp

        var c41 = con41, x1m = x1mth2, x7m = x7thm1
        if isDeep {
            let cosisq = cosip * cosip
            c41 = 3 * cosisq - 1
            x1m = 1 - cosisq
            x7m = 7 * cosisq - 1
        }
        let mrt = rl * (1 - 1.5 * temp2 * betal * c41) + 0.5 * temp1 * x1m * cos2u
        guard mrt >= 1 else { return nil }
        su -= 0.25 * temp2 * x7m * sin2u
        let xnode = nodep + 1.5 * temp2 * cosip * sin2u
        let xinc = xincp + 1.5 * temp2 * cosip * sinip * cos2u
        let mvt = rdotl - nm * temp1 * x1m * sin2u / K.xke
        let rvdot = rvdotl + nm * temp1 * (x1m * cos2u + 1.5 * c41) / K.xke

        // --- orientation vectors
        let sinsu = sin(su), cossu = cos(su)
        let snod = sin(xnode), cnod = cos(xnode)
        let sini = sin(xinc), cosi = cos(xinc)
        let xmx = -snod * cosi
        let xmy = cnod * cosi
        let uVec = SIMD3(xmx * sinsu + cnod * cossu, xmy * sinsu + snod * cossu, sini * sinsu)
        let vVec = SIMD3(xmx * cossu - cnod * sinsu, xmy * cossu - snod * sinsu, sini * cossu)
        let position = uVec * (mrt * K.earthRadius)
        let velocity = (uVec * mvt + vVec * rvdot) * K.kmPerSec
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return nil }
        return State(position: position, velocity: velocity)
    }

    // MARK: - Deep space

    /// dspace: secular lunar/solar rates plus the 12 h and 24 h resonances.
    private func applyResonance(
        _ t: Double, em: inout Double, argpm: inout Double, inclm: inout Double,
        mm: inout Double, nodem: inout Double, nm: inout Double
    ) {
        let d = deep
        let theta = (gsto + t * K.rptim).truncatingRemainder(dividingBy: K.twoPi)
        em += d.dedt * t
        inclm += d.didt * t
        argpm += d.domdt * t
        nodem += d.dnodt * t
        mm += d.dmdt * t
        guard d.irez != 0 else { return }

        let fasx2 = 0.13130908, fasx4 = 2.8843198, fasx6 = 0.37448087
        let g22 = 5.7686396, g32 = 0.95240898, g44 = 1.8014998, g52 = 1.0508330, g54 = 4.4108898
        let stepp = 720.0, step2 = 259200.0
        var atime = 0.0
        var xni = no
        var xli = d.xlamo
        let delt = t > 0 ? stepp : -stepp
        var xndt = 0.0, xldot = 0.0, xnddt = 0.0
        while true {
            xldot = xni + d.xfact
            if d.irez != 2 {
                xndt = d.del1 * sin(xli - fasx2) + d.del2 * sin(2 * (xli - fasx4)) + d.del3 * sin(3 * (xli - fasx6))
                xnddt = d.del1 * cos(xli - fasx2) + 2 * d.del2 * cos(2 * (xli - fasx4))
                    + 3 * d.del3 * cos(3 * (xli - fasx6))
            } else {
                let xomi = argpo + argpdot * atime
                let x2omi = xomi + xomi
                let x2li = xli + xli
                let a = d.d2201 * sin(x2omi + xli - g22) + d.d2211 * sin(xli - g22)
                let b = d.d3210 * sin(xomi + xli - g32) + d.d3222 * sin(-xomi + xli - g32)
                let c = d.d4410 * sin(x2omi + x2li - g44) + d.d4422 * sin(x2li - g44)
                let e = d.d5220 * sin(xomi + xli - g52) + d.d5232 * sin(-xomi + xli - g52)
                let f = d.d5421 * sin(xomi + x2li - g54) + d.d5433 * sin(-xomi + x2li - g54)
                xndt = a + b + c + e + f
                let a2 = d.d2201 * cos(x2omi + xli - g22) + d.d2211 * cos(xli - g22)
                let b2 = d.d3210 * cos(xomi + xli - g32) + d.d3222 * cos(-xomi + xli - g32)
                let e2 = d.d5220 * cos(xomi + xli - g52) + d.d5232 * cos(-xomi + xli - g52)
                let c2 = d.d4410 * cos(x2omi + x2li - g44) + d.d4422 * cos(x2li - g44)
                let f2 = d.d5421 * cos(xomi + x2li - g54) + d.d5433 * cos(-xomi + x2li - g54)
                xnddt = a2 + b2 + e2 + 2 * (c2 + f2)
            }
            xnddt *= xldot
            guard abs(t - atime) >= stepp else { break }
            xli += xldot * delt + xndt * step2
            xni += xndt * delt + xnddt * step2
            atime += delt
        }
        let ft = t - atime
        nm = xni + xndt * ft + xnddt * ft * ft * 0.5
        let xl = xli + xldot * ft + xndt * ft * ft * 0.5
        mm = d.irez != 1 ? xl - 2 * nodem + 2 * theta : xl - nodem - argpm + theta
    }

    /// dpper: long-period lunar and solar wobble.
    private func applyPeriodics(
        _ t: Double, ep: inout Double, inclp: inout Double, nodep: inout Double,
        argpp: inout Double, mp: inout Double
    ) {
        let d = deep
        let zns = 1.19459e-5, zes = 0.01675, znl = 1.5835218e-4, zel = 0.05490

        var zm = d.zmos + zns * t
        var zf = zm + 2 * zes * sin(zm)
        var sinzf = sin(zf)
        var f2 = 0.5 * sinzf * sinzf - 0.25
        var f3 = -0.5 * sinzf * cos(zf)
        let ses = d.se2 * f2 + d.se3 * f3
        let sis = d.si2 * f2 + d.si3 * f3
        let sls = d.sl2 * f2 + d.sl3 * f3 + d.sl4 * sinzf
        let sghs = d.sgh2 * f2 + d.sgh3 * f3 + d.sgh4 * sinzf
        let shs = d.sh2 * f2 + d.sh3 * f3

        zm = d.zmol + znl * t
        zf = zm + 2 * zel * sin(zm)
        sinzf = sin(zf)
        f2 = 0.5 * sinzf * sinzf - 0.25
        f3 = -0.5 * sinzf * cos(zf)
        let sel = d.ee2 * f2 + d.e3 * f3
        let sil = d.xi2 * f2 + d.xi3 * f3
        let sll = d.xl2 * f2 + d.xl3 * f3 + d.xl4 * sinzf
        let sghl = d.xgh2 * f2 + d.xgh3 * f3 + d.xgh4 * sinzf
        let shll = d.xh2 * f2 + d.xh3 * f3

        let pe = ses + sel
        let pinc = sis + sil
        let pl = sls + sll
        var pgh = sghs + sghl
        var ph = shs + shll

        inclp += pinc
        ep += pe
        let sinip = sin(inclp), cosip = cos(inclp)
        if inclp >= 0.2 {
            ph /= sinip
            pgh -= cosip * ph
            argpp += pgh
            nodep += ph
            mp += pl
        } else {
            // Lyddane's form, for orbits close to the equator.
            let sinop = sin(nodep), cosop = cos(nodep)
            let alfdp = sinip * sinop + ph * cosop + pinc * cosip * sinop
            let betdp = sinip * cosop - ph * sinop + pinc * cosip * cosop
            nodep = nodep.truncatingRemainder(dividingBy: K.twoPi)
            let xls = mp + argpp + cosip * nodep + pl + pgh - pinc * nodep * sinip
            let xnoh = nodep
            nodep = atan2(alfdp, betdp)
            if abs(xnoh - nodep) > .pi {
                nodep += nodep < xnoh ? K.twoPi : -K.twoPi
            }
            mp += pl
            argpp = xls - mp - cosip * nodep
        }
    }

    /// dscom and dsinit: everything about the Moon, Sun and resonance that is fixed at epoch.
    private static func makeDeep(
        epoch1950: Double, ecco: Double, argpo: Double, inclo: Double, nodeo: Double,
        mo: Double, no: Double, gsto: Double, mdot: Double, nodedot: Double, xpidot: Double, eccsq: Double
    ) -> Deep {
        let zes = 0.01675, zel = 0.05490
        let c1ss = 2.9864797e-6, c1l = 4.7968065e-7
        let zsinis = 0.39785416, zcosis = 0.91744867
        let zcosgs = 0.1945905, zsings = -0.98088458
        var d = Deep()

        let snodm = sin(nodeo), cnodm = cos(nodeo)
        let sinomm = sin(argpo), cosomm = cos(argpo)
        let sinim = sin(inclo), cosim = cos(inclo)
        let emsq = eccsq
        let betasq = 1 - emsq
        let rtemsq = betasq.squareRoot()

        let day = epoch1950 + 18261.5
        let xnodce = (4.5236020 - 9.2422029e-4 * day).truncatingRemainder(dividingBy: K.twoPi)
        let stem = sin(xnodce), ctem = cos(xnodce)
        let zcosil = 0.91375164 - 0.03568096 * ctem
        let zsinil = (1 - zcosil * zcosil).squareRoot()
        let zsinhl = 0.089683511 * stem / zsinil
        let zcoshl = (1 - zsinhl * zsinhl).squareRoot()
        let gam = 5.8351514 + 0.0019443680 * day
        var zx = 0.39785416 * stem / zsinil
        let zy = zcoshl * ctem + 0.91744867 * zsinhl * stem
        zx = atan2(zx, zy) + gam - xnodce
        let zcosgl = cos(zx), zsingl = sin(zx)

        struct Body {
            var s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0, s5 = 0.0, s6 = 0.0, s7 = 0.0
            var z1 = 0.0, z2 = 0.0, z3 = 0.0
            var z11 = 0.0, z12 = 0.0, z13 = 0.0, z21 = 0.0, z22 = 0.0, z23 = 0.0
            var z31 = 0.0, z32 = 0.0, z33 = 0.0
        }
        func body(_ zcosg: Double, _ zsing: Double, _ zcosi: Double, _ zsini: Double,
                  _ zcosh: Double, _ zsinh: Double, _ cc: Double) -> Body {
            var b = Body()
            let a1 = zcosg * zcosh + zsing * zcosi * zsinh
            let a3 = -zsing * zcosh + zcosg * zcosi * zsinh
            let a7 = -zcosg * zsinh + zsing * zcosi * zcosh
            let a8 = zsing * zsini
            let a9 = zsing * zsinh + zcosg * zcosi * zcosh
            let a10 = zcosg * zsini
            let a2 = cosim * a7 + sinim * a8
            let a4 = cosim * a9 + sinim * a10
            let a5 = -sinim * a7 + cosim * a8
            let a6 = -sinim * a9 + cosim * a10
            let x1 = a1 * cosomm + a2 * sinomm
            let x2 = a3 * cosomm + a4 * sinomm
            let x3 = -a1 * sinomm + a2 * cosomm
            let x4 = -a3 * sinomm + a4 * cosomm
            let x5 = a5 * sinomm
            let x6 = a6 * sinomm
            let x7 = a5 * cosomm
            let x8 = a6 * cosomm
            b.z31 = 12 * x1 * x1 - 3 * x3 * x3
            b.z32 = 24 * x1 * x2 - 6 * x3 * x4
            b.z33 = 12 * x2 * x2 - 3 * x4 * x4
            b.z1 = 3 * (a1 * a1 + a2 * a2) + b.z31 * emsq
            b.z2 = 6 * (a1 * a3 + a2 * a4) + b.z32 * emsq
            b.z3 = 3 * (a3 * a3 + a4 * a4) + b.z33 * emsq
            b.z11 = -6 * a1 * a5 + emsq * (-24 * x1 * x7 - 6 * x3 * x5)
            b.z12 = -6 * (a1 * a6 + a3 * a5)
                + emsq * (-24 * (x2 * x7 + x1 * x8) - 6 * (x3 * x6 + x4 * x5))
            b.z13 = -6 * a3 * a6 + emsq * (-24 * x2 * x8 - 6 * x4 * x6)
            b.z21 = 6 * a2 * a5 + emsq * (24 * x1 * x5 - 6 * x3 * x7)
            b.z22 = 6 * (a4 * a5 + a2 * a6)
                + emsq * (24 * (x2 * x5 + x1 * x6) - 6 * (x4 * x7 + x3 * x8))
            b.z23 = 6 * a4 * a6 + emsq * (24 * x2 * x6 - 6 * x4 * x8)
            b.z1 = b.z1 + b.z1 + betasq * b.z31
            b.z2 = b.z2 + b.z2 + betasq * b.z32
            b.z3 = b.z3 + b.z3 + betasq * b.z33
            b.s3 = cc / no
            b.s2 = -0.5 * b.s3 / rtemsq
            b.s4 = b.s3 * rtemsq
            b.s1 = -15 * ecco * b.s4
            b.s5 = x1 * x3 + x2 * x4
            b.s6 = x2 * x3 + x1 * x4
            b.s7 = x2 * x4 - x1 * x3
            return b
        }
        let s = body(zcosgs, zsings, zcosis, zsinis, cnodm, snodm, c1ss)
        let m = body(zcosgl, zsingl, zcosil, zsinil,
                     zcoshl * cnodm + zsinhl * snodm, snodm * zcoshl - cnodm * zsinhl, c1l)

        d.zmol = (4.7199672 + 0.22997150 * day - gam).truncatingRemainder(dividingBy: K.twoPi)
        d.zmos = (6.2565837 + 0.017201977 * day).truncatingRemainder(dividingBy: K.twoPi)
        d.se2 = 2 * s.s1 * s.s6
        d.se3 = 2 * s.s1 * s.s7
        d.si2 = 2 * s.s2 * s.z12
        d.si3 = 2 * s.s2 * (s.z13 - s.z11)
        d.sl2 = -2 * s.s3 * s.z2
        d.sl3 = -2 * s.s3 * (s.z3 - s.z1)
        d.sl4 = -2 * s.s3 * (-21 - 9 * emsq) * zes
        d.sgh2 = 2 * s.s4 * s.z32
        d.sgh3 = 2 * s.s4 * (s.z33 - s.z31)
        d.sgh4 = -18 * s.s4 * zes
        d.sh2 = -2 * s.s2 * s.z22
        d.sh3 = -2 * s.s2 * (s.z23 - s.z21)
        d.ee2 = 2 * m.s1 * m.s6
        d.e3 = 2 * m.s1 * m.s7
        d.xi2 = 2 * m.s2 * m.z12
        d.xi3 = 2 * m.s2 * (m.z13 - m.z11)
        d.xl2 = -2 * m.s3 * m.z2
        d.xl3 = -2 * m.s3 * (m.z3 - m.z1)
        d.xl4 = -2 * m.s3 * (-21 - 9 * emsq) * zel
        d.xgh2 = 2 * m.s4 * m.z32
        d.xgh3 = 2 * m.s4 * (m.z33 - m.z31)
        d.xgh4 = -18 * m.s4 * zel
        d.xh2 = -2 * m.s2 * m.z22
        d.xh3 = -2 * m.s2 * (m.z23 - m.z21)

        // --- dsinit
        let q22 = 1.7891679e-6, q31 = 2.1460748e-6, q33 = 2.2123015e-7
        let root22 = 1.7891679e-6, root44 = 7.3636953e-9, root54 = 2.1765803e-9
        let root32 = 3.7393792e-7, root52 = 1.1428639e-7
        let znl = 1.5835218e-4, zns = 1.19459e-5

        if no < 0.0052359877, no > 0.0034906585 { d.irez = 1 }
        if no >= 8.26e-3, no <= 9.24e-3, ecco >= 0.5 { d.irez = 2 }

        let nearEquator = inclo < 5.2359877e-2 || inclo > .pi - 5.2359877e-2
        let ses = s.s1 * zns * s.s5
        let sis = s.s2 * zns * (s.z11 + s.z13)
        let sls = -zns * s.s3 * (s.z1 + s.z3 - 14 - 6 * emsq)
        let sghs = s.s4 * zns * (s.z31 + s.z33 - 6)
        var shs = nearEquator ? 0 : -zns * s.s2 * (s.z21 + s.z23)
        if sinim != 0 { shs /= sinim }
        let sgs = sghs - cosim * shs
        d.dedt = ses + m.s1 * znl * m.s5
        d.didt = sis + m.s2 * znl * (m.z11 + m.z13)
        d.dmdt = sls - znl * m.s3 * (m.z1 + m.z3 - 14 - 6 * emsq)
        let sghl = m.s4 * znl * (m.z31 + m.z33 - 6)
        let shll = nearEquator ? 0 : -znl * m.s2 * (m.z21 + m.z23)
        d.domdt = sgs + sghl
        d.dnodt = shs
        if sinim != 0 {
            d.domdt -= cosim / sinim * shll
            d.dnodt += shll / sinim
        }
        guard d.irez != 0 else { return d }

        let theta = gsto.truncatingRemainder(dividingBy: K.twoPi)
        let aonv = pow(no / K.xke, K.x2o3)
        if d.irez == 2 {
            let e = ecco, e2 = eccsq
            let e3 = e * e2
            let cosisq = cosim * cosim
            func poly(_ a: Double, _ b: Double, _ c: Double, _ dd: Double) -> Double {
                a + b * e + c * e2 + dd * e3
            }
            let g201 = -0.306 - (e - 0.64) * 0.440
            let g211, g310, g322, g410, g422, g520: Double
            if e <= 0.65 {
                g211 = poly(3.616, -13.2470, 16.2900, 0)
                g310 = poly(-19.302, 117.3900, -228.4190, 156.5910)
                g322 = poly(-18.9068, 109.7927, -214.6334, 146.5816)
                g410 = poly(-41.122, 242.6940, -471.0940, 313.9530)
                g422 = poly(-146.407, 841.8800, -1629.014, 1083.4350)
                g520 = poly(-532.114, 3017.977, -5740.032, 3708.2760)
            } else {
                g211 = poly(-72.099, 331.819, -508.738, 266.724)
                g310 = poly(-346.844, 1582.851, -2415.925, 1246.113)
                g322 = poly(-342.585, 1554.908, -2366.899, 1215.972)
                g410 = poly(-1052.797, 4758.686, -7193.992, 3651.957)
                g422 = poly(-3581.690, 16178.110, -24462.770, 12422.520)
                g520 = e > 0.715
                    ? poly(-5149.66, 29936.92, -54087.36, 31324.56)
                    : poly(1464.74, -4664.75, 3763.64, 0)
            }
            let g533, g521, g532: Double
            if e < 0.7 {
                g533 = poly(-919.22770, 4988.6100, -9064.7700, 5542.21)
                g521 = poly(-822.71072, 4568.6173, -8491.4146, 5337.524)
                g532 = poly(-853.66600, 4690.2500, -8624.7700, 5341.4)
            } else {
                g533 = poly(-37995.780, 161616.52, -229838.20, 109377.94)
                g521 = poly(-51752.104, 218913.95, -309468.16, 146349.42)
                g532 = poly(-40023.880, 170470.89, -242699.48, 115605.82)
            }
            let sini2 = sinim * sinim
            let f220 = 0.75 * (1 + 2 * cosim + cosisq)
            let f221 = 1.5 * sini2
            let f321 = 1.875 * sinim * (1 - 2 * cosim - 3 * cosisq)
            let f322 = -1.875 * sinim * (1 + 2 * cosim - 3 * cosisq)
            let f441 = 35 * sini2 * f220
            let f442 = 39.3750 * sini2 * sini2
            let f522 = 9.84375 * sinim * (sini2 * (1 - 2 * cosim - 5 * cosisq)
                + 0.33333333 * (-2 + 4 * cosim + 6 * cosisq))
            let f523 = sinim * (4.92187512 * sini2 * (-2 - 4 * cosim + 10 * cosisq)
                + 6.56250012 * (1 + 2 * cosim - 3 * cosisq))
            let f542 = 29.53125 * sinim * (2 - 8 * cosim + cosisq * (-12 + 8 * cosim + 10 * cosisq))
            let f543 = 29.53125 * sinim * (-2 - 8 * cosim + cosisq * (12 + 8 * cosim - 10 * cosisq))
            var temp1 = 3 * no * no * aonv * aonv
            var temp = temp1 * root22
            d.d2201 = temp * f220 * g201
            d.d2211 = temp * f221 * g211
            temp1 *= aonv
            temp = temp1 * root32
            d.d3210 = temp * f321 * g310
            d.d3222 = temp * f322 * g322
            temp1 *= aonv
            temp = 2 * temp1 * root44
            d.d4410 = temp * f441 * g410
            d.d4422 = temp * f442 * g422
            temp1 *= aonv
            temp = temp1 * root52
            d.d5220 = temp * f522 * g520
            d.d5232 = temp * f523 * g532
            temp = 2 * temp1 * root54
            d.d5421 = temp * f542 * g521
            d.d5433 = temp * f543 * g533
            d.xlamo = (mo + nodeo + nodeo - theta - theta).truncatingRemainder(dividingBy: K.twoPi)
            d.xfact = mdot + d.dmdt + 2 * (nodedot + d.dnodt - K.rptim) - no
        } else {
            let g200 = 1 + emsq * (-2.5 + 0.8125 * emsq)
            let g310 = 1 + 2 * emsq
            let g300 = 1 + emsq * (-6 + 6.60937 * emsq)
            let f220 = 0.75 * (1 + cosim) * (1 + cosim)
            let f311 = 0.9375 * sinim * sinim * (1 + 3 * cosim) - 0.75 * (1 + cosim)
            let f330 = 1.875 * pow(1 + cosim, 3)
            let base = 3 * no * no * aonv * aonv
            d.del2 = 2 * base * f220 * g200 * q22
            d.del3 = 3 * base * f330 * g300 * q33 * aonv
            d.del1 = base * f311 * g310 * q31 * aonv
            d.xlamo = (mo + nodeo + argpo - theta).truncatingRemainder(dividingBy: K.twoPi)
            d.xfact = mdot + xpidot + d.dmdt + d.domdt + d.dnodt - (no + K.rptim)
        }
        return d
    }
}
