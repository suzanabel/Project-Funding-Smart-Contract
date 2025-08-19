;; Define the contract
(define-data-var contract-admin principal tx-sender)

;; Define constants for errors
(define-constant ERR-UNAUTHORIZED-ACCESS (err u100))
(define-constant ERR-DUPLICATE-ENTRY (err u101))
(define-constant ERR-ENTRY-NOT-FOUND (err u102))
(define-constant ERR-BALANCE-INSUFFICIENT (err u103))
(define-constant ERR-PROJECT-NOT-FOUND (err u104))
(define-constant ERR-EXPENSE-NOT-FOUND (err u105))
(define-constant ERR-INVALID-PARAMETERS (err u106))

;; Define constants for access levels
(define-constant ACCESS-OWNER u1)
(define-constant ACCESS-MANAGER u2)
(define-constant ACCESS-PARTICIPANT u3)

;; Define data maps
(define-map access-levels { account: principal } { level: uint })

(define-map projects
  { id: uint }
  { 
    title: (string-utf8 50), 
    details: (string-utf8 255), 
    funding-goal: uint, 
    funds-raised: uint, 
    state: (string-ascii 20)
  })

(define-map contributions
  { id: uint }
  { contributor: principal, project-id: uint, value: uint, block-time: uint })

(define-map expenditures
  { id: uint }
  { 
    project-id: uint, 
    phase: uint, 
    details: (string-utf8 255), 
    value: uint, 
    state: (string-ascii 20)
  })

;; Define data variables
(define-data-var project-counter uint u0)
(define-data-var contribution-counter uint u0)
(define-data-var expenditure-counter uint u0)

;; Helper functions
(define-private (has-access (account principal) (minimum-level uint))
  (let ((access-data (default-to { level: u0 } (map-get? access-levels { account: account }))))
    (>= (get level access-data) minimum-level)))

(define-private (get-latest-phase (project-id uint))
  (var-get expenditure-counter))

;; Access management functions
(define-public (assign-access (account principal) (new-level uint))
  (let ((current-level (default-to u0 (get level (map-get? access-levels { account: account })))))
    (if (and 
          (is-eq tx-sender (var-get contract-admin))
          (<= new-level ACCESS-PARTICIPANT)
          (not (is-eq account tx-sender))  ;; Ensure account is not setting their own access
          (or (is-eq new-level ACCESS-OWNER)
              (is-eq new-level ACCESS-MANAGER)
              (is-eq new-level ACCESS-PARTICIPANT)))
        (ok (map-set access-levels { account: account } { level: new-level }))
        ERR-UNAUTHORIZED-ACCESS)))

(define-public (revoke-access (account principal))
  (if (and 
        (is-eq tx-sender (var-get contract-admin))
        (is-some (map-get? access-levels { account: account }))
        (not (is-eq account tx-sender)))  ;; Ensure account is not removing their own access
      (ok (map-delete access-levels { account: account }))
      ERR-UNAUTHORIZED-ACCESS))

;; Main functions
(define-public (create-project (title (string-utf8 50)) (details (string-utf8 255)) (funding-goal uint))
  (let 
    ((project-id (+ (var-get project-counter) u1)))
    (if (and (has-access tx-sender ACCESS-MANAGER)
             (> (len title) u0)
             (> (len details) u0)
             (> funding-goal u0))
        (begin
          (map-set projects
            { id: project-id }
            { 
              title: title, 
              details: details, 
              funding-goal: funding-goal, 
              funds-raised: u0, 
              state: "active" 
            })
          (var-set project-counter project-id)
          (ok project-id))
        ERR-INVALID-PARAMETERS)))

(define-read-only (get-project (id uint))
  (match (map-get? projects { id: id })
    project (ok project)
    ERR-PROJECT-NOT-FOUND))

(define-public (fund-project (project-id uint) (value uint))
  (let 
    ((project (unwrap! (get-project project-id) ERR-PROJECT-NOT-FOUND)))
    (if (and (> value u0)
             (< project-id (var-get project-counter))  ;; Check if project-id is valid
             (is-some (map-get? projects { id: project-id })))
        (match (stx-transfer? value tx-sender (as-contract tx-sender))
          success (begin
            (map-set projects
              { id: project-id }
              (merge project { funds-raised: (+ (get funds-raised project) value) }))
            (map-set contributions
              { id: (+ (var-get contribution-counter) u1) }
              { contributor: tx-sender, project-id: project-id, value: value, block-time: block-height })
            (var-set contribution-counter (+ (var-get contribution-counter) u1))
            (ok true))
          error ERR-BALANCE-INSUFFICIENT)
        ERR-INVALID-PARAMETERS)))

(define-public (record-expenditure (project-id uint) (details (string-utf8 255)) (value uint))
  (let 
    ((project (unwrap! (get-project project-id) ERR-PROJECT-NOT-FOUND)))
    (if (and (has-access tx-sender ACCESS-OWNER)
             (> (len details) u0)
             (> value u0)
             (< project-id (var-get project-counter)))  ;; Check if project-id is valid
        (let
          ((phase (+ (get-latest-phase project-id) u1))
           (expenditure-id (+ (var-get expenditure-counter) u1)))
          (begin
            (map-set expenditures
              { id: expenditure-id }
              { 
                project-id: project-id, 
                phase: phase, 
                details: details, 
                value: value, 
                state: "pending" 
              })
            (var-set expenditure-counter expenditure-id)
            (ok phase)))
        ERR-INVALID-PARAMETERS)))

(define-public (validate-expenditure (project-id uint) (phase uint))
  (let 
    ((expenditure-entry (unwrap! (map-get? expenditures { id: phase }) ERR-EXPENSE-NOT-FOUND))
     (project (unwrap! (get-project project-id) ERR-PROJECT-NOT-FOUND)))
    (if (and (has-access tx-sender ACCESS-OWNER)
             (is-eq (get project-id expenditure-entry) project-id)
             (< project-id (var-get project-counter))  ;; Check if project-id is valid
             (< phase (var-get expenditure-counter)))  ;; Check if phase is valid
        (if (<= (get value expenditure-entry) (get funds-raised project))
            (begin
              (map-set expenditures
                { id: phase }
                (merge expenditure-entry { state: "approved" }))
              (ok true))
            ERR-BALANCE-INSUFFICIENT)
        ERR-UNAUTHORIZED-ACCESS)))

;; Get a single contribution by ID
(define-read-only (get-contribution-by-id (contribution-id uint))
  (match (map-get? contributions { id: contribution-id })
    contribution (ok contribution)
    ERR-ENTRY-NOT-FOUND))

;; Get a single expenditure entry by ID
(define-read-only (get-expenditure-by-id (expenditure-id uint))
  (match (map-get? expenditures { id: expenditure-id })
    expense (ok expense)
    ERR-ENTRY-NOT-FOUND))

;; Get the total number of contributions
(define-read-only (get-contribution-total)
  (ok (var-get contribution-counter)))

;; Get the total number of expenditure entries
(define-read-only (get-expenditure-total)
  (ok (var-get expenditure-counter)))

;; Contract initialization
(define-private (setup-contract)
  (begin
    (map-set access-levels { account: tx-sender } { level: ACCESS-OWNER })
    (var-set contract-admin tx-sender)))

(setup-contract)