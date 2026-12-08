# Inbo VBP pipeline

This repo contains all the logic used to run the data-processing pipeline for the [Flemish Biodiversity Portal (VBP)](https://natuurdata.inbo.be).
The main repository, containing the configuration and building of the micro-services can be found [here](https://github.com/inbo/vlaams-biodiversiteitsportaal).

## Structure

./terraform contains a terraform module that should suffice to install everything on an AWS environment

./lambdas contains the code for a few lambdas, used by the pipeline

## Flemish red-list status

In dev, `conservationStatusListPriority` selects dr85 and dr86 in increasing
priority order. The selected status describes the taxon in Flanders and is
indexed as `stateConservation` for its matched occurrences, regardless of
their location. The global IUCN status is separate. Other environments have
no configured lists; their list IDs and precedence must be configured
separately.

Deploy a pipeline image containing support for this option before deploying
the configuration. Refresh the species-list cache and reindex affected
occurrence datasets for list changes to appear in the filter.
