// MultiClampCommanderReader.cs
// Read-only access to MultiClamp 700B Commander settings that the telegraph does
// not carry (Rs compensation, Cp fast/slow, pipette offset, holding, leak
// subtraction, bridge balance, neutralization), through the vendor's
// AxMultiClampMsg API (MCCMSG, API version 1.0.0.9). Only Get functions are
// called: nothing here changes an amplifier setting.
//
// Build (64-bit, .NET Framework 4):
//   C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:library
//     /platform:x64 /optimize /out:FortenbachLab.MultiClampCommander.dll MultiClampCommanderReader.cs
//
// Values are SI as the API returns them (F, Ohm, s, V, A, Hz), except the Rs
// compensation correction/prediction, which are percent. Booleans are 0/1.
// A value that could not be read is NaN and the reason is in Error.

using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace FortenbachLab
{
    public sealed class MultiClampCommanderReader : IDisposable
    {
        public const string DefaultDllPath =
            @"C:\Program Files\Molecular Devices\MultiClamp 700B Commander\3rd Party Support\AxMultiClampMsg\AxMultiClampMsg.dll";
        const string DLL = "AxMultiClampMsg.dll";
        const string API_VERSION = "1.0.0.9";
        const uint HW_TYPE_MC700B = 1;
        const int ERR_NOERROR = 6000, ERR_MCCNOTOPEN = 6002, ERR_INVALIDHANDLE = 6003,
                  ERR_INVALIDPARAMETER = 6004, ERR_MSGTIMEOUT = 6005;

        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern IntPtr LoadLibrary(string path);

        [DllImport(DLL, CharSet = CharSet.Ansi)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_CheckAPIVersion(string version);
        [DllImport(DLL)] static extern IntPtr MCCMSG_CreateObject(ref int err);
        [DllImport(DLL)] static extern void MCCMSG_DestroyObject(IntPtr h);
        [DllImport(DLL)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_SetTimeOut(IntPtr h, uint ms, ref int err);
        [DllImport(DLL, CharSet = CharSet.Ansi)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_FindFirstMultiClamp(IntPtr h, ref uint model, StringBuilder serial,
            uint bufSize, ref uint com, ref uint device, ref uint channel, ref int err);
        [DllImport(DLL, CharSet = CharSet.Ansi)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_FindNextMultiClamp(IntPtr h, ref uint model, StringBuilder serial,
            uint bufSize, ref uint com, ref uint device, ref uint channel, ref int err);
        [DllImport(DLL, CharSet = CharSet.Ansi)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_SelectMultiClamp(IntPtr h, uint model, string serial,
            uint com, uint device, uint channel, ref int err);
        [DllImport(DLL, CharSet = CharSet.Ansi)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_BuildErrorText(IntPtr h, int err, StringBuilder buf, uint maxLen);
        [DllImport(DLL)] [return: MarshalAs(UnmanagedType.Bool)]
        static extern bool MCCMSG_GetMode(IntPtr h, ref uint mode, ref int err);

        delegate bool DGet(IntPtr h, ref double v, ref int err);
        delegate bool BGet(IntPtr h, ref int v, ref int err);

        [DllImport(DLL)] static extern bool MCCMSG_GetRsCompEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetRsCompCorrection(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetRsCompPrediction(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetRsCompBandwidth(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetWholeCellCompEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetWholeCellCompCap(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetWholeCellCompResist(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetFastCompCap(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetFastCompTau(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetSlowCompCap(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetSlowCompTau(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetSlowCompTauX20Enable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetPipetteOffset(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetHoldingEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetHolding(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetLeakSubEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetLeakSubResist(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetOscKillerEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetBridgeBalEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetBridgeBalResist(IntPtr h, ref double v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetNeutralizationEnable(IntPtr h, ref int v, ref int err);
        [DllImport(DLL)] static extern bool MCCMSG_GetNeutralizationCap(IntPtr h, ref double v, ref int err);

        IntPtr handle = IntPtr.Zero;

        /// <summary>The amplifier channel that was selected, e.g. "700B serial 00123456 channel 1".</summary>
        public string Description { get; private set; }
        /// <summary>Every 700B channel Commander reported, one per line.</summary>
        public string Available { get; private set; }
        /// <summary>Names of the last Read(), in the same order as Values.</summary>
        public string[] Names { get; private set; }
        /// <summary>Values of the last Read() (SI; percent for Rs correction/prediction; 0/1 for switches; NaN if unread).</summary>
        public double[] Values { get; private set; }
        /// <summary>Empty when every value was read; otherwise why some were not.</summary>
        public string Error { get; private set; }

        public MultiClampCommanderReader(uint channel, string serial, uint timeoutMs, string dllPath)
        {
            string path = string.IsNullOrEmpty(dllPath) ? DefaultDllPath : dllPath;
            if (LoadLibrary(path) == IntPtr.Zero)
                throw new DllNotFoundException("Could not load " + path +
                    " (Win32 error " + Marshal.GetLastWin32Error() + ")");
            if (!MCCMSG_CheckAPIVersion(API_VERSION))
                throw new InvalidOperationException("AxMultiClampMsg.dll does not support API " + API_VERSION);
            int err = 0;
            handle = MCCMSG_CreateObject(ref err);
            if (handle == IntPtr.Zero) throw new InvalidOperationException("MCCMSG_CreateObject failed (" + err + ")");
            MCCMSG_SetTimeOut(handle, timeoutMs, ref err);

            // enumerate Commander's amplifiers and pick the 700B channel asked for
            var found = new List<string>();
            uint pick = uint.MaxValue; string pickSerial = null; uint pickCom = 0, pickDev = 0;
            var sb = new StringBuilder(32);
            uint model = 0, com = 0, dev = 0, chan = 0;
            bool ok = MCCMSG_FindFirstMultiClamp(handle, ref model, sb, (uint)sb.Capacity, ref com, ref dev, ref chan, ref err);
            while (ok)
            {
                string s = sb.ToString();
                found.Add((model == HW_TYPE_MC700B ? "700B" : "700A") + " serial " + s + " channel " + chan);
                if (model == HW_TYPE_MC700B && chan == channel && pick == uint.MaxValue &&
                    (string.IsNullOrEmpty(serial) || s == serial))
                { pick = chan; pickSerial = s; pickCom = com; pickDev = dev; }
                sb.Clear();
                ok = MCCMSG_FindNextMultiClamp(handle, ref model, sb, (uint)sb.Capacity, ref com, ref dev, ref chan, ref err);
            }
            Available = string.Join("\n", found);
            if (pick == uint.MaxValue)
            {
                Dispose();
                throw new InvalidOperationException(found.Count == 0
                    ? "Commander reported no MultiClamp (is MultiClamp Commander running?)"
                    : "No 700B channel " + channel + (string.IsNullOrEmpty(serial) ? "" : " with serial " + serial) +
                      " among: " + string.Join("; ", found));
            }
            if (!MCCMSG_SelectMultiClamp(handle, HW_TYPE_MC700B, pickSerial, pickCom, pickDev, pick, ref err))
            {
                string why = ErrorText(err);
                Dispose();
                throw new InvalidOperationException("MCCMSG_SelectMultiClamp failed: " + why);
            }
            Description = "700B serial " + pickSerial + " channel " + pick;
            Names = new string[0]; Values = new double[0]; Error = "";
        }

        public MultiClampCommanderReader(uint channel) : this(channel, null, 1000, null) { }

        string ErrorText(int err)
        {
            var b = new StringBuilder(256);
            if (handle != IntPtr.Zero && MCCMSG_BuildErrorText(handle, err, b, (uint)b.Capacity))
                return b.ToString() + " (" + err + ")";
            return "error " + err;
        }

        /// <summary>Read the current settings. Returns false if any value could not be read.</summary>
        public bool Read()
        {
            var names = new List<string>(); var vals = new List<double>(); var errs = new List<string>();
            if (handle == IntPtr.Zero) { Error = "reader is closed"; Names = new string[0]; Values = new double[0]; return false; }
            bool fatal = false;

            Action<string, DGet> d = (name, f) =>
            {
                names.Add(name);
                if (fatal) { vals.Add(double.NaN); return; }
                double v = 0; int e = 0;
                if (f(handle, ref v, ref e)) vals.Add(v);
                else { vals.Add(double.NaN); errs.Add(name + ": " + ErrorText(e)); if (e == ERR_MCCNOTOPEN || e == ERR_MSGTIMEOUT || e == ERR_INVALIDHANDLE) fatal = true; }
            };
            Action<string, BGet> b = (name, f) =>
            {
                names.Add(name);
                if (fatal) { vals.Add(double.NaN); return; }
                int v = 0, e = 0;
                if (f(handle, ref v, ref e)) vals.Add(v != 0 ? 1.0 : 0.0);
                else { vals.Add(double.NaN); errs.Add(name + ": " + ErrorText(e)); if (e == ERR_MCCNOTOPEN || e == ERR_MSGTIMEOUT || e == ERR_INVALIDHANDLE) fatal = true; }
            };

            uint mode = 99; int me = 0;
            names.Add("mode");
            if (MCCMSG_GetMode(handle, ref mode, ref me)) vals.Add(mode);
            else { vals.Add(double.NaN); errs.Add("mode: " + ErrorText(me)); fatal = me == ERR_MCCNOTOPEN || me == ERR_MSGTIMEOUT || me == ERR_INVALIDHANDLE; }

            d("pipetteOffset", MCCMSG_GetPipetteOffset);
            if (mode == 0)          // V-Clamp
            {
                b("rsCompEnable", MCCMSG_GetRsCompEnable);
                d("rsCompCorrection", MCCMSG_GetRsCompCorrection);
                d("rsCompPrediction", MCCMSG_GetRsCompPrediction);
                d("rsCompBandwidth", MCCMSG_GetRsCompBandwidth);
                b("wholeCellCompEnable", MCCMSG_GetWholeCellCompEnable);
                d("wholeCellCompCap", MCCMSG_GetWholeCellCompCap);
                d("wholeCellCompResist", MCCMSG_GetWholeCellCompResist);
                d("fastCompCap", MCCMSG_GetFastCompCap);
                d("fastCompTau", MCCMSG_GetFastCompTau);
                d("slowCompCap", MCCMSG_GetSlowCompCap);
                d("slowCompTau", MCCMSG_GetSlowCompTau);
                b("slowCompTauX20Enable", MCCMSG_GetSlowCompTauX20Enable);
                b("holdingEnable", MCCMSG_GetHoldingEnable);
                d("holding", MCCMSG_GetHolding);
                b("leakSubEnable", MCCMSG_GetLeakSubEnable);
                d("leakSubResist", MCCMSG_GetLeakSubResist);
                b("oscKillerEnable", MCCMSG_GetOscKillerEnable);
            }
            else if (mode == 1)     // I-Clamp
            {
                b("holdingEnable", MCCMSG_GetHoldingEnable);
                d("holding", MCCMSG_GetHolding);
                b("bridgeBalEnable", MCCMSG_GetBridgeBalEnable);
                d("bridgeBalResist", MCCMSG_GetBridgeBalResist);
                b("neutralizationEnable", MCCMSG_GetNeutralizationEnable);
                d("neutralizationCap", MCCMSG_GetNeutralizationCap);
                b("oscKillerEnable", MCCMSG_GetOscKillerEnable);
            }
            Names = names.ToArray(); Values = vals.ToArray();
            Error = string.Join("; ", errs);
            return errs.Count == 0;
        }

        public void Dispose()
        {
            if (handle != IntPtr.Zero) { MCCMSG_DestroyObject(handle); handle = IntPtr.Zero; }
        }
    }
}
