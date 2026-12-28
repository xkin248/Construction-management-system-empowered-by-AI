# FYP scope update — 28 December 2026

## Current system scope

- Two roles: Site Manager and Worker. Worker levels are General Worker, Semi Skilled Worker, Skilled Worker, and Foreman.
- Managers manually assign workers from the managed roster and can use AI Auto-Assign Worker as a reviewable allocation aid.
- Project progress is monitored from task status, progress logs, evidence review, and the periodically refreshed management dashboard. The system does not predict future project progress or completion dates.
- Attendance records actual check-in/check-out timestamps, GPS geofence results, a mandatory live check-in selfie, and an optional check-out photo.
- Current daily common tasks are Take Toolbox, Return Toolbox, and Housekeeping. Foreman inspection is a separate workflow.
- Project Files use Daily Site Photo, Drawings, Delivery Order, and Request for Inspection categories.

## Retired scope

- AI Progress Prediction
- Attendance Time Settings and time-window attendance restrictions
- Morning Briefing / Safety Briefing as an active daily task

Historical rows and completed evidence are retained only for compatibility and audit history; they are not active workflows.

## Required thesis and SRS edits

### Chapter 1 — objectives and scope

Keep the AI Auto-Assign Worker objective. Remove any objective, claim, or diagram that says the system predicts construction progress, forecasts completion dates, or measures matching accuracy without supporting evidence. Exclude Attendance Time Settings and Morning Briefing from the stated scope.

### Chapter 4 — implementation

Describe AI as trade matching and manager-reviewable worker allocation. Describe actual task-progress monitoring and dashboard refresh separately from prediction. Document GPS/selfie attendance and the optional checkout photo; do not describe time-window restrictions.

### Chapter 5 — testing and conclusion

Replace prediction and attendance-time-setting cases with tests for retired-feature absence, actual progress refresh, manual/AI assignment, GPS/selfie attendance, independent toolbox take/return evidence, housekeeping, inspection, task-evidence review, and file categorisation. Client UAT remains required and must not be reported as developer-test acceptance.
