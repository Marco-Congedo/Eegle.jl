```@meta
CurrentModule = Eegle
```

## Processing.jl

This module implements **Processing** for EEG data.

**See also** [Preprocessing.jl](@ref)

## Methods

|  Function      |           Description             |
|:-----------------------|:----------------------------------|
| [`Eegle.Processing.filtfilt`](@ref) | digital filtering of EEG data |
| [`Eegle.Processing.car!`](@ref) | re-reference EEG data to the common average reference |
| [`Eegle.Processing.globalFieldPower`](@ref) | global field power |
| [`Eegle.Processing.globalFieldRMS`](@ref) | global field root mean square |
| [`Eegle.Processing.epoching`](@ref) | epoching of spontaneous EEG  |
| [`Eegle.Processing.normalizeMean!`](@ref) | normalize to unit mean the rows, columns, or both of a matrix  |

📖

```@docs
    Eegle.Processing.filtfilt
    Eegle.Processing.car!
    Eegle.Processing.globalFieldPower
    Eegle.Processing.globalFieldRMS
    Eegle.Processing.epoching
    Eegle.Processing.normalizeMean!
```
