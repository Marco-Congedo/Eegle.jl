# Tutorial IS 1

[💻 Full Code](@ref "Code for Tutorial IS 1")

A common task in the analysis of continuous EEG recording is to localize the sources in the frequency domain using an inverse solution.

This tutorial uses the [`EXAMPLE_Normative_1`](@ref) example normative EEG file provided with **Eegle** and shows how to

1. read the example file (in ASCII text format) and associated file of sensor labels
2. plot the EEG data
3. compute the average cross-spectra 
4. load a leadfield matrix for the data and compute the eLORETA transfer matrix
5. compute the source localization in the frequency domain (absolute power, relative power and completely normalized power)
6. plot the source localizations above on a brain mesh in 2D and 3D.

!!! info
    - For options on plotting EEG data see the [EEGPlot](https://github.com/Marco-Congedo/EEGPlot.jl) package
    - For options on cross-spectra computations see the [crossSpectra](https://marco-congedo.github.io/FourierAnalysis.jl/stable/crossspectra/) function
    - For obtaining leadfields see the [Leadfields](https://github.com/Marco-Congedo/Leadfields.jl) package
    - For details on transfer matrices see the [Xloreta](https://github.com/Marco-Congedo/Xloreta.jl) package
    - For the cortical plots see the [CortexPlot](https://github.com/Marco-Congedo/CortexPlot.jl) package.


![](../assets/banner_IS.png)

Tell Julia the packages to be used

```julia
using Eegle, GLMakie, Colors, EEGPlot, CortexPlot
```

Load the example file and the associated sensor labels file.

This is a 80s recording on a 20yo woman with
- *sampling rate* : 128 
- *number of electrodes*: 19
- *high-pass filter*: 1.5 Hz. 

The following functions are in **Eegle** module [InOut.jl](@ref).

```julia
X = readASCII(EXAMPLE_Normative_1)

sensors = readSensors(EXAMPLE_Normative_1_sensors)

# sampling rate, chosen frequency resolution and #electrodes
sr, fr, ne = 128, 1, length(sensors)

```

Inverse solutions are computed from data referenced to the common average reference (car).
In the following block we do re-reference the EEG data and we plot them.
```julia
car!(X) # in Eegle.Processing
eegplot(X, sr, sensors) # from package EEGPlot
```

A new window will pop up lokking like the figure here below (check the taskbar or dock). The plot is inspectable, you can scroll the data, change the scaling, etc.

![Figure 1](../assets/Fig1_Tutorial_Inverse_Solutions_1.png)

Next, we compute the average cross-spectra at 1Hz resolution using the [Welch method](https://en.wikipedia.org/wiki/Welch%27s_method) (50% overlapping sliding windows)
```julia
𝐂 = crossSpectra(X, sr, sr*fr)
```

We now get a leadfield matrix for our montage and we compute the
eLORETA transfer matrix, using `100` as regularization (chosen empirically).
```julia
voxels = 5002 # can be 2503 or 5002.
K, ename, eloc, gridloc = leadfield(sensors; voxels) # from Leadfields.jl 
K./=mean(abs.(K)) # a global scaling to keep the range proper
T = eLORETA(K, 100) # from Xloreta.jl 

# just for fun, we check that the transfer matrix is correct – see Xloreta.jl 
psfLocError(K, T) == 0 ? println("OK") : println("Error")
```

!!! warning
    The amount of regularization is critical for minimum norm inverse solutions
    such as eLORETA. It should be carefully chosen, possibly with the help of 
    a cross-validation procedure.


We can now compute the source localization in the frequency domain.
We will create 40 images, corresponding to all 1Hz-spaced frequencies
from 1Hz to 40Hz. This entails computing the current density vectors for the frequency bins corresponding to these frequencies (`cov2cd`),
stacking the current density vectors horizontally (`hcat`),
and computing from them the squared module for each voxel (`cd2sm`).
All this can be done in Julia in one line, as

```julia
J = cd2sm(hcat((cov2cd(T, real(𝐂.y[f])) for f = 1:f2b(40, sr, sr*fr))...))
```

`J` holds the absolute power. Let us compute also the relative power and the completely normalized power – see [`Eegle.Processing.normalizeMean!`](@ref).

```julia
relJ = copy(J)
relJ = normalizeMean!(relJ, 2; verbose=true)
cnJ = copy(J)
normalizeMean!(cnJ, 3; verbose=true)
```

Finally, we visualize the results using [CortexPlot](https://github.com/Marco-Congedo/CortexPlot.jl). 

!!! note 
    The dashboard will open in a new window. It is resizable and can be inspected using several controls. 
    
!!! warning
    If the cortex meshes do not appear
    install in your current environment GLMakie v0.13.13.

```julia
cortex_dashboard(J; title="Absolute Power: Frames are frequencies in Hz", voxels) 

cortex_dashboard(relJ; title="Relative Power: Frames are frequencies in Hz", voxels) 

cortex_dashboard(cnJ; title="Completely Normalized Power: Frames are frequencies in Hz", voxels) 
```

The following two figures show the completely normalized power
at 6Hz (frame 6) and at 11Hz (frame 11). The first is the 
typical central frequency for the frontal midline theta rhythm,
which is localized in the anterior cingulate, as expected.
The second is the peak posterior dominant frequency for this recording,
as shown by the spectral analysis carried out in [Tutorial SA 1](@ref),
and is localized in the parietal regions, which is seen in many subjects. 

![Figure 1](../assets/Fig2_Tutorial_Inverse_Solutions_1.png)
![Figure 1](../assets/Fig3_Tutorial_Inverse_Solutions_1.png)


***
#### Code for Tutorial IS 1

```@example
using Eegle # hide
parseTutorial("Tutorial Inverse Solutions 1") # hide
```

[⬆️ Go to Top  ](@ref "Tutorial IS 1")
[🥳 More Tutorials](@ref "Tutorials")